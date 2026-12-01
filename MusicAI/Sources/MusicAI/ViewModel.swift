import AVFoundation
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct Instrument: Identifiable, Hashable {
    let name: String
    let program: Int
    /// A rule-based piano chords / arpeggios entry rather than a model-generated part.
    var texture = false
    /// Extend writes chords for this instrument (for a voice to be sung to) instead of a melody line.
    var chords = false
    var id: Int { program + (texture ? 1000 : 0) + (chords ? 2000 : 0) }
    static let all = [
        Instrument(name: "Piano", program: 0), Instrument(name: "Electric piano", program: 4),
        Instrument(name: "Guitar (nylon)", program: 24), Instrument(name: "Violin", program: 40),
        Instrument(name: "Cello", program: 42), Instrument(name: "Trumpet", program: 56),
        Instrument(name: "Alto sax", program: 65), Instrument(name: "Flute", program: 73),
        Instrument(name: "Synth lead", program: 80),
        Instrument(name: "Voice (sings your lyrics)", program: 53),
    ]
    /// What Extend offers: the melody instruments, and chords on piano or guitar.
    static let extend = all + [Instrument(name: "Piano chords", program: 0, chords: true),
                               Instrument(name: "Guitar chords", program: 24, chords: true)]
}

enum ViewMode: String { case roll, sheet }

/// Whether a Hugging Face model is already on disk, so the UI can say "downloaded" instead of "8 GB download".
enum ModelCache {
    static func isDownloaded(_ repo: String) -> Bool {
        let name = "models--" + repo.replacingOccurrences(of: "/", with: "--")
        // where the backend keeps its downloads: HF_HUB_CACHE, else the T7 drive when plugged in, else ~/.cache
        var hubs = [URL(fileURLWithPath: "/Volumes/T7/AIModels/huggingface-hub"),
                    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub")]
        if let env = ProcessInfo.processInfo.environment["HF_HUB_CACHE"] { hubs.insert(URL(fileURLWithPath: env), at: 0) }
        return hubs.contains { hub in
            let snaps = hub.appendingPathComponent("\(name)/snapshots")
            guard let shas = try? FileManager.default.contentsOfDirectory(atPath: snaps.path) else { return false }
            return shas.contains { sha in
            let dir = snaps.appendingPathComponent(sha)
            let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            // fileExists follows the symlink into blobs/, so a missing or partial download reads as not downloaded
            return files.contains { $0.hasSuffix(".safetensors") && FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
            }
        }
    }
}

/// One approved change to the accompaniment, with the option as it was before, so that it can be undone.
struct PartStep {
    let before: Candidate
    let label: String
}

/// Everything the results area shows, so that a step can be gone back to. The files themselves stay on disk.
struct Snapshot {
    var progressions: [ProgOption] = []
    var selectedProgID: UUID?
    var candidates: [Candidate]
    var selectedID: UUID?
    var partOptions: [PartCandidate]
    var selectedPartID: UUID?
    var partHistory: [PartStep]
    var expansionHistory: [(candidates: [Candidate], selectedID: UUID?)]
}

/// One step in the history pane: what was done, and the state it left behind.
struct HistoryEntry: Identifiable {
    var id = UUID()
    let title: String
    let detail: String
    let time: Date
    var snapshot: Snapshot
    var panel: [String: Any] = [:]       // the settings in the panels when the step finished, to put back when it is returned to
}

/// A note in the hand editor, in beats (not seconds), so it lines up with the bars.
struct EditNote: Identifiable, Equatable {
    var id = UUID()
    var pitch: Int
    var start: Double
    var dur: Double
}

/// The editing model's question: "bars N would have to change as well; may I?"
/// Who sings a part: a lead, optionally others with them (a duet or choir of up to four), the same notes or a harmony each.
struct Singers: Equatable {
    var lead = "en"
    var extras: Set<String> = []
    var harmonize = false
}

struct EditSuggestion {
    let bars: [Int]
    let reason: String
    let targets: [Int]      // the bars this edit was already allowed to change
}

/// A key's tonic (pitch class 0-11). The mode is chosen separately, so any tonic can be combined with any mode.
struct KeyChoice: Hashable, Identifiable {
    let name: String
    let tonic: Int
    var id: String { name }
    static let all: [KeyChoice] = [("C", 0), ("C♯ / D♭", 1), ("D", 2), ("E♭", 3), ("E", 4), ("F", 5), ("F♯ / G♭", 6),
                                   ("G", 7), ("A♭", 8), ("A", 9), ("B♭", 10), ("B", 11)]
        .map { KeyChoice(name: $0.0, tonic: $0.1) }
}

/// The scales the melody can be written in. "auto" leaves it to the prompt: minor for a sad request, major otherwise.
enum Mode {
    static let all: [(id: String, name: String)] = [
        ("auto", "Auto (from prompt)"), ("major", "1 · Ionian (major)"), ("dorian", "2 · Dorian"), ("phrygian", "3 · Phrygian"),
        ("lydian", "4 · Lydian"), ("mixolydian", "5 · Mixolydian"), ("minor", "6 · Aeolian (minor)"), ("locrian", "7 · Locrian"),
    ]
}

extension Instrument {
    /// Instruments offered in "one at a time" mode (General MIDI program numbers; 128 = drums).
    static let parts: [Instrument] = [
        ("Piano", 0), ("Electric piano", 4), ("Harpsichord", 6), ("Vibraphone", 11), ("Marimba", 12), ("Organ", 19),
        ("Nylon guitar", 24), ("Steel guitar", 25), ("Acoustic bass", 32), ("Finger bass", 33), ("Violin", 40),
        ("Viola", 41), ("Cello", 42), ("Contrabass", 43), ("Harp", 46), ("Timpani", 47), ("String ensemble", 48),
        ("Choir", 52), ("Trumpet", 56), ("Trombone", 57), ("Tuba", 58), ("French horn", 60), ("Brass section", 61),
        ("Alto sax", 65), ("Tenor sax", 66), ("Oboe", 68), ("Bassoon", 70), ("Clarinet", 71), ("Piccolo", 72),
        ("Flute", 73), ("Pan flute", 75), ("Warm pad", 89), ("Drums", 128),
    ].map { Instrument(name: $0.0, program: $0.1) }
        + [Instrument(name: "Piano chords & arpeggios", program: 0, texture: true)]

    /// The name of an instrument as the parts list calls it (128 = drums).
    static func partName(_ program: Int) -> String {
        program == 128 ? "Drums" : (parts.first { $0.program == program && !$0.texture }?.name ?? all.first { $0.program == program }?.name ?? "Instrument \(program)")
    }

    /// Left-hand patterns for the piano chords & arpeggios entry (matches texture.py).
    static let pianoStyles: [(id: String, name: String)] = [
        ("mix", "Mix of patterns"), ("arpeggio", "Arpeggios"), ("alberti", "Alberti bass"),
        ("block", "Block chords"), ("oompah", "Bass + chords"), ("sustained", "Sustained chords"),
    ]
}

@MainActor
final class ViewModel: ObservableObject {
    /// Which step the wizard in the left column shows (1 progression, 2 motif, 3 extend, 4 edit, 5 parts, 6 enrich).
    @Published var step = 1
    // Stage 1: melody
    @Published var prompt = ""          // anything else to say, beyond the mood chips (optional)
    @Published var moods: Set<String> = ["gentle", "hopeful"]
    /// The motif's own mood and style, once the user changes it there. nil: the motif follows the one chosen in step 1.
    @Published var motifMoodsOverride: Set<String>?
    var motifMoods: Set<String> { motifMoodsOverride ?? moods }
    static let moodChips = ["gentle", "hopeful", "playful", "joyful", "dreamy", "lullaby", "folk", "dance", "march",
                            "sad", "dark", "mysterious", "dramatic", "epic"]
    /// What is sent as the prompt: the chosen moods, then whatever was typed; a plain default when both are empty.
    var effectivePrompt: String {
        let chosen = Self.moodChips.filter { motifMoods.contains($0) }
        let extra = motifDescription
        var parts: [String] = []
        if !chosen.isEmpty { parts.append("Mood and style: \(chosen.joined(separator: ", ")).") }
        if !extra.isEmpty { parts.append(extra) }
        return parts.isEmpty ? "A simple, memorable motif." : parts.joined(separator: " ")
    }
    /// The motif's "anything else": the words written in step 1 unless changed here. Chords typed in step 1 are not a description.
    @Published var motifTextOverride = false
    var followedDescription: String {
        let words = progPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.looksLikeChords(words) ? "" : words
    }
    var motifDescription: String { (motifTextOverride ? prompt : followedDescription).trimmingCharacters(in: .whitespacesAndNewlines) }

    /// True when every word is a chord name ("Dm7 G7 | Cmaj7"), so the text is a progression and not a description.
    static func looksLikeChords(_ text: String) -> Bool {
        let words = text.replacingOccurrences(of: "|", with: " ").split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" })
        guard !words.isEmpty else { return false }
        let chord = try! NSRegularExpression(pattern: "^(%|[A-Ga-g][#b♯♭]?((maj|min|mi|dim|aug|sus|add|M|m|o|°|ø|Δ|\\+|-|\\d+|#\\d+|b\\d+|\\(|\\)|/[A-Ga-g][#b♯♭]?))*)$")
        return words.allSatisfy { chord.firstMatch(in: String($0), range: NSRange(location: 0, length: $0.utf16.count)) != nil }
    }

    func surpriseMoods() { moods = Set(Self.moodChips.shuffled().prefix(2)) }
    func surpriseMotifMoods() { motifMoodsOverride = Set(Self.moodChips.shuffled().prefix(2)) }
    @Published var bars = 4.0

    // Step 1: the chord progression. The mood chips, key, mode, time signature and LLM are shared with the motif step.
    @Published var progPrompt = ""                 // words about the harmony, or chords typed out
    @Published var progBars = 4.0
    @Published var progCount = 3.0
    @Published var progressionOptions: [ProgOption] = []
    @Published var selectedProgID: UUID?
    // Setup (first run, and the Setup button)
    @Published var showSetup = false
    @Published var setupStep = 0
    @Published var setupStatus = SetupStatus()
    @Published var hostBase = ""
    @Published var hostKey = ""
    @Published var hostMessage = ""
    @Published var hostOK = false
    @Published var testingHost = false
    @Published var claudeMessage = ""
    @Published var claudeOK = false
    @Published var downloadProgress: [String: Double] = [:]      // repo -> 0...1 while downloading
    @Published var downloadMessage: [String: String] = [:]
    // Step 3 (extend): the new bars carry on the progression chosen in step 1 unless the user modifies it.
    @Published var modifyExpandChords = false
    @Published var expandChordPrompt = ""
    @Published var extendChordOptions: [ProgOption] = []
    var selectedProgression: ProgOption? { progressionOptions.first { $0.id == selectedProgID } }
    /// What the progression is asked for with: the mood chips and the user's own words.
    var progressionRequest: String {
        let chosen = Self.moodChips.filter { moods.contains($0) }
        let extra = progPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if !chosen.isEmpty { parts.append("Mood and style: \(chosen.joined(separator: ", ")).") }
        if !extra.isEmpty { parts.append(extra) }
        return parts.joined(separator: " ")
    }
    /// Chords the user types for the motif / the new bars (e.g. "Dm7 G7 | Cmaj7 | Am7 D7"); empty = the app chooses.
    @Published var motifProgression = ""
    @Published var expandProgression = ""
    /// The chords of each bar of the piece on show (`chordsFor`), as the chord strip shows and edits them.
    @Published var chordBars: [[ChordCell]] = []
    @Published var chordsFor: URL?
    @Published var chordKey = ""
    /// A mode of its own for some bars ("" = the piece's), what each bar is called (e.g. "C lydian"), and the modes to pick from.
    @Published var chordModes: [String] = []
    @Published var chordLabels: [String] = []
    @Published var modeNames: [String] = []
    @Published var modeEditing: Int?
    @Published var motifModes = ""
    @Published var expandModes = ""
    @Published var chordEditing: Int?          // the bar whose chords are being typed in the strip
    @Published var chordEditText = ""
    @Published var instrument = Instrument.all[0] {
        didSet { expandInstrument = instrument }      // step 3 carries on with the motif's instrument unless told otherwise
    }
    @Published var sig = "4/4"
    static let timeSigs = ["4/4", "3/4", "2/4", "6/8", "5/4", "7/8", "12/8"]
    @Published var bpmText = "80"
    @Published var keyChoice: KeyChoice?   // nil = Auto: use a key named in the prompt, else the LLM picks one
    @Published var keyMode = "auto"        // "auto", or one of Mode.all
    @Published var resolveEnding = true
    @Published var phrasing = 1   // 0 flowing, 1 balanced, 2 spacious: rests between ideas and phrases
    // The character sliders, each 0...10. The backend says where they start (plan.SLIDER_DEFAULTS); the ones not listed
    // here (fit the harmony, phrase endings) keep those defaults, and avoiding scale runs follows shape.
    @Published var shapeSlider = 5.0    // smooth (0) .. jumpy (10)
    @Published var pulseSlider = 2.0    // notes start on the beat
    @Published var strictSlider = 10.0  // relaxed (0) .. strict (10): how many notes may be outside the scale
    @Published var dynamicsSlider = 5.0 // flat (0) .. expressive (10): how much the loudness varies
    @Published var flavorSlider = 5.0   // how much the mode's own note (Lydian #4, Dorian ♮6...) is brought out
    var sliderValues: [String: Any] {
        ["shape": shapeSlider, "pulse": pulseSlider, "flavor": flavorSlider, "strict": strictSlider, "dynamics": dynamicsSlider]
    }
    /// The mode picker's choices that have a note of their own to bring out (Modal flavor does nothing in major or minor).
    var modeHasFlavor: Bool { !["auto", "major", "minor"].contains(keyMode) }
    private func applySliderDefaults(_ d: [String: Double]) {
        shapeSlider = d["shape"] ?? shapeSlider; pulseSlider = d["pulse"] ?? pulseSlider
        flavorSlider = d["flavor"] ?? flavorSlider; strictSlider = d["strict"] ?? strictSlider
        dynamicsSlider = d["dynamics"] ?? dynamicsSlider; accompDynamics = dynamicsSlider
        expandTheme = d["theme"] ?? expandTheme
        copySettingsToExpansion()
    }
    /// Step 3 starts from step 2's settings; after that each step keeps its own.
    private func copySettingsToExpansion() {
        expandShape = shapeSlider; expandDynamics = dynamicsSlider
        expandComplexity = complexity; expandCount = optionCount; expandResolve = resolveEnding
    }
    @Published var complexity = 3.0
    @Published var optionCount = 4.0
    @Published var llm = "7B"

    // Step 3: expanding the chosen melody. It has its own settings, because each expansion can want a different character.
    @Published var expandBars = 4.0                // bars added at a time
    @Published var expandComplexity = 3.0
    @Published var expandCount = 3.0
    @Published var expandDirection = ""            // anything else to say about the new bars (optional)
    @Published var expandMoves: Set<String> = []
    @Published var expandInstrument = Instrument.all[0]   // the instrument the new bars are written for
    @Published var expandSingers = Singers()               // ... and, for the Voice instrument, who sings them
    /// What each "what should the new bars do" chip tells the engine. The second one only means something to the LLM.
    static let moves: [(label: String, text: String)] = [
        ("continue", "Continue the melody naturally."), ("answer the motif", "Answer the opening motif, like a reply to it."),
        ("build up", "Build up: gradually busier and higher, with more energy."), ("climax", "Reach a climax: the highest and most intense point."),
        ("calm down", "Calm down: quieter, simpler and lower."),
        ("contrast", "Contrast with what came before: a different character."),
    ]
    static let llmOnlyMoves: Set<String> = ["answer the motif"]
    var effectiveDirection: String {
        let chosen = Self.moves.filter { expandMoves.contains($0.label) }.map(\.text)
        return (chosen + [expandDirection.trimmingCharacters(in: .whitespacesAndNewlines)]).filter { !$0.isEmpty }.joined(separator: " ")
    }
    @Published var expandShape = 5.0
    @Published var expandTheme = 0.0                // how strongly the opening motif comes back in the new bars
    @Published var expandDynamics = 5.0
    @Published var expandResolve = true
    @Published var expandPhrasing = 1               // 0 flowing, 1 balanced, 2 spacious: rests between the ideas and phrases of the new bars
    @Published var expansionHistory: [(candidates: [Candidate], selectedID: UUID?)] = []   // the options before each expansion
    var expandJustRan = false
    private var lastExpandBars = 4.0
    private var lastExpandLabel = ""
    /// Copy bars of the melody onto its end: from (1 = the start) to (0 = the last bar), this many times.
    @Published var repeatFrom = 1
    @Published var repeatTo = 0
    @Published var repeatTimes = 1
    var repeatBars: (from: Int, to: Int) {
        let to = repeatTo == 0 ? barCount : min(repeatTo, barCount)
        return (min(max(repeatFrom, 1), max(to, 1)), max(to, 1))
    }
    /// Step 3 sends step 2's sliders with its own three on top.
    var expandSliderValues: [String: Any] {
        sliderValues.merging(["shape": expandShape, "theme": expandTheme, "dynamics": expandDynamics]) { $1 }
    }
    /// Only "answer the motif" needs the language model; every other move is written by the Anticipation model.
    var expandEngine: String { expandMoves.isDisjoint(with: Self.llmOnlyMoves) ? "hybrid" : "llm" }
    // Step 4: editing the melody, by hand or by asking the LLM to change only the bars that are named
    @Published var editing = false                 // the piano roll is the note editor
    @Published var editNotes: [EditNote] = []
    @Published var editSelected: UUID?
    @Published var editInstruction = ""
    @Published var editBarsText = ""
    @Published var editCount = 2.0
    @Published var editSuggestion: EditSuggestion?
    private var editLabel: String?                 // set while an edit is running; the history entry it will get
    private var editRequest: (source: URL, instruction: String, bars: [Int])?
    var editDirty: Bool { guard let c = selected else { return false }; return editNotes != Self.editNotes(of: c, part: editPart) }
    /// Which line step 4 works on: "melody", or "vocal" (the sung line added in step 5).
    @Published var editPart = "melody"
    static let vocalChannel = 1                    // text2music.VOCAL_CHANNEL
    /// The chosen melody has a sung line over it.
    var hasSung: Bool { selected.map { c in c.programs.contains(53) && c.notes.contains { $0.channel == Self.vocalChannel } } ?? false }
    var editPartName: String { editPart == "vocal" && hasSung ? "vocal" : "melody" }

    // Step 5: the singing voice, a sung line over the chosen melody
    @Published var singSingers = Singers()
    @Published var singStart = 0.0                 // 0: right after the bars already sung
    @Published var singBars = 4.0
    @Published var singCount = 3.0
    /// Editing, like expanding, changes the melody, so it is only offered before any accompaniment exists.
    var canEdit: Bool { canExpand }
    var canEditBusyHint: Bool { editLabel != nil }
    /// Expanding changes the melody, so it is only offered before any accompaniment exists.
    var canExpand: Bool { ready && !busy && selected != nil && partOptions.isEmpty }
    // Stage 2: accompaniment
    @Published var ensemble = 0.0
    @Published var partDirection = ""
    @Published var directionNote = ""   // what the backend understood from the direction
    // One-at-a-time mode: pick an instrument, choose among its options, approve, repeat
    @Published var partInstrument = Instrument.parts.first { $0.program == 40 } ?? Instrument.parts[0]
    @Published var partOptionCount = 3.0
    @Published var accompDynamics = 5.0   // how much the accompaniment's loudness varies; 5 = normal
    @Published var pianoStyle = "mix"
    @Published var partOptions: [PartCandidate] = []
    @Published var selectedPartID: UUID?
    @Published var partHistory: [PartStep] = []     // the option before each change to the accompaniment, for Undo
    private var pendingPartLabel = ""
    /// The bars the next instrument plays in: from (1 = the start) to (0 = the end).
    @Published var partFrom = 1
    @Published var partTo = 0
    /// Step 6 is kept in the same history as step 5's parts, so Undo and History treat it like one more part.
    static let enrichLabel = "Enrichment"
    private var pendingEnrich: (before: Candidate, rerolled: Bool)?
    var isEnriched: Bool { partHistory.last?.label == Self.enrichLabel }
    @Published var size = "small"

    @Published var status = "Starting backend…"
    @Published var log = ""
    @Published var ready = false
    @Published var busy = false
    /// True when a request has been running for a long time without a single message from the backend.
    @Published var stalled = false
    /// True after the Python process has exited unexpectedly, until a new one reports ready.
    @Published var backendDown = false
    private var lastEvent = Date()
    private var watchdog: Timer?
    private static let stallSeconds: TimeInterval = 240
    @Published var candidates: [Candidate] = []
    @Published var selectedID: UUID?

    /// Piano roll or engraved sheet music for the main view; the user's choice is remembered.
    @Published var viewMode: ViewMode = ViewMode(rawValue: UserDefaults.standard.string(forKey: "viewMode") ?? "") ?? .roll {
        didSet {
            UserDefaults.standard.set(viewMode.rawValue, forKey: "viewMode")
            ensureSheet()
        }
    }
    @Published var sheetPages: [URL: URL] = [:]   // MIDI file -> rendered HTML
    @Published var sheetLoading: Set<URL> = []
    @Published var sheetErrors: [URL: String] = [:]
    @Published var pdfBusy = false

    // Sessions: one folder per project holding every file it produces
    @Published var sessionName = ViewModel.defaultSessionName()
    @Published var sessionURL: URL?
    private let logicLink = LogicLink()
    private var linkWatch: AnyCancellable?
    private var linkSent = ""

    init() {
        linkWatch = objectWillChange.debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.sendToLogic() }
    }

    /// The plugin in Logic plays whatever option is showing; send it again only when that changes.
    private func sendToLogic() {
        guard let url = displayURL else { return }
        let key = "\(url.path)|\(displayTempo)"
        guard key != linkSent else { return }
        linkSent = key
        let name = displayTitle.isEmpty ? sessionName : "\(sessionName) – \(displayTitle)"
        logicLink.publish(name: name, tempo: displayTempo, notes: displayNotes, programs: MidiPrograms.of(url))
    }
    @Published var sessions: [SessionInfo] = []
    private var pdfJob: (midi: URL, destination: URL)?
    /// How the backend's direction report starts (see direction.describe); the app shows that line under the box.
    private static let directionPrefixes = ["Understood", "Matched keywords", "Couldn't turn"]
    private var pendingOpen: URL?   // MIDI whose MusicXML should open in a notation app once engraved
    private var exporter: PDFExporter?

    @Published var playingURL: URL?
    @Published var playhead: Double = 0

    private let backend = Backend()
    private var player: MidiPlayer?
    private var timer: Timer?
    private nonisolated static let soundBank = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    var selected: Candidate? { candidates.first { $0.id == selectedID } }
    /// What the big piano roll shows: the finished piece, else the picked melody, else the first option.
    var selectedPart: PartCandidate? { partOptions.first { $0.id == selectedPartID } }
    /// What the main view shows: a part option being auditioned (the whole piece with it), else the piece so far.
    var displayNotes: [Note] { selectedPart?.notes ?? (selected ?? candidates.first)?.notes ?? [] }
    var displayTempo: Int { (selected ?? candidates.first)?.tempo ?? 90 }
    var displayURL: URL? { selectedPart?.url ?? (selected ?? candidates.first)?.url }
    var highlightChannel: Int? { selectedPart.map(\.channel) }
    /// The piece the next instrument will be added to: the chosen option, with whatever it has so far.
    var currentPieceURL: URL? { selected?.url }
    var presentPrograms: Set<Int> { Set(selected?.programs ?? []) }
    /// How many bars the chosen option has.
    var barCount: Int {
        guard let c = selected else { return 0 }
        return max(1, Int((c.duration * Double(c.tempo) / 60 / beatsPerBar - 0.01).rounded(.up)))
    }
    /// The bars the next instrument is written for, kept inside the piece.
    var partBars: (from: Int, to: Int) {
        let to = partTo == 0 ? barCount : min(partTo, barCount)
        return (min(max(partFrom, 1), max(to, 1)), max(to, 1))
    }
    /// An instrument cannot play twice in the same bars (take it out of them first), but it can in others.
    var partInstrumentTaken: Bool {
        guard let c = selected else { return false }
        let r = partBars
        return c.layers.contains { $0.program == partInstrument.program && $0.from <= r.to && $0.to >= r.from }
    }
    /// "Cello, bars 1-4" for each instrument of the accompaniment.
    var layerNames: [String] {
        (selected?.layers ?? []).map { "\(Instrument.partName($0.program)), bars \($0.from)–\($0.to)" }
    }
    var displayDuration: Double { displayNotes.map(\.end).max() ?? 0 }
    var displayTitle: String {
        if let c = selected ?? candidates.first { return c.layers.isEmpty ? "Option \(c.index)" : "Option \(c.index) with accompaniment" }
        return ""
    }
    /// The tempo typed in the field, kept inside what the app supports (blank or junk falls back to 80).
    var bpm: Int { min(max(Int(bpmText) ?? 80, 40), 220) }
    var hasPrompt: Bool { true }   // the prompt is optional: with nothing chosen a plain default is used

    func start() {
        backend.onEvent = { [weak self] ev in self?.handle(ev) }
        Backend.extraEnvironment = { ViewModel.hostEnvironment() }
        launchBackend()
        watchdog = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.busy, !self.stalled,
                      Date().timeIntervalSince(self.lastEvent) > Self.stallSeconds else { return }
                self.stalled = true
                self.status = "No response from the backend for \(Int(Self.stallSeconds / 60)) minutes. "
                    + "It may be stuck: use Restart backend."
            }
        }
    }

    private func launchBackend() {
        lastEvent = Date()
        stalled = false
        backendDown = false
        do { try backend.start() } catch {
            status = "Could not start Python backend: \(error.localizedDescription)"
        }
    }

    /// Kill the Python process and start a fresh one (used when it has crashed or stopped responding). Loaded models
    /// are lost, so the next generation loads them again. Files already written are untouched.
    func restartBackend() {
        stop()
        ready = false
        busy = false
        pdfBusy = false
        pdfJob = nil
        sheetLoading = []
        status = "Restarting the backend…"
        launchBackend()
    }

    func shutdown() { watchdog?.invalidate(); backend.stop() }

    private func handle(_ ev: BackendEvent) {
        lastEvent = Date()
        stalled = false
        switch ev {
        case .session(let name, let path, let oldPath):
            if let oldPath, let path, oldPath != path { remap(from: oldPath, to: path) }
            sessionURL = path
            sessionName = name
        case .sessions(let items):
            sessions = items
        case .ready(let sliders):
            applySliderDefaults(sliders)
            ready = true
            backendDown = false
            send(["cmd": "session_list"])
            status = "Ready. Describe a motif and press Generate motifs."
            showSetupIfFirstRun()
        case .voices(let items):
            if !items.isEmpty {
                let added = items.first { item in !voiceChoices.contains { $0.key == item.key } }
                voiceChoices = items.map { ($0.key, Self.shortVoiceName($0.name)) }
                if let added { singers.lead = added.key; expandSingers.lead = added.key; singSingers.lead = added.key; status = "Voice “\(added.name)” is ready." }
                for which in [\ViewModel.singers, \ViewModel.expandSingers, \ViewModel.singSingers] {
                    let keys = Set(voiceChoices.map(\.key))
                    if !keys.contains(self[keyPath: which].lead) { self[keyPath: which].lead = "en" }
                    self[keyPath: which].extras.formIntersection(keys)
                }
            }
        case .chords(let path, let key, let bars, let modes, let labels, let modeNames):
            chordsFor = path
            chordKey = key
            chordBars = bars
            chordModes = modes
            chordLabels = labels
            self.modeNames = modeNames
        case .lyricsInfo(let text, let ok):
            lyricsInfo = text
            lyricsOK = ok
            if lyricsCheckBusy { busy = false; lyricsCheckBusy = false }
        case .vocal(let url, let backing):
            vocalURL = url
            if let backing { mixVocal(url, with: backing) } else { if let m = singingFor { sungAudio[m] = url }; playVocal() }
        case .log(let text):
            // direction.describe() in the backend starts its one-line report with one of these
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if Self.directionPrefixes.contains(where: { trimmed.hasPrefix($0) }) { directionNote = trimmed }
            log += text + "\n"
            status = text.trimmingCharacters(in: .whitespaces)
        case .error(let text):
            busy = false
            if expandJustRan || editLabel != nil, let last = expansionHistory.popLast() {   // the expansion or edit failed: keep what there was
                candidates = last.candidates
                selectedID = last.selectedID
            }
            expandJustRan = false
            editLabel = nil
            pendingEnrich = nil
            pdfBusy = false      // whatever was running is over: don't leave the buttons locked
            pdfJob = nil
            sheetLoading = []
            if text.hasPrefix("Python backend exited") { ready = false; backendDown = true }
            status = text
            log += "ERROR: \(text)\n"
        case .candidate(let c):
            candidates.append(c)
            status = "Option \(c.index) ready"
            ensureSheet()
        case .notation(let midi, let html, let paged):
            if paged {
                if let job = pdfJob, job.midi == midi { writePDF(html: html, to: job.destination) }
            } else {
                sheetLoading.remove(midi)
                sheetPages[midi] = html
                if pendingOpen == midi { pendingOpen = nil; openMusicXML(for: midi) }
            }
        case .notationError(let midi, let text):
            sheetLoading.remove(midi)
            sheetErrors[midi] = text
            if pdfBusy, pdfJob?.midi == midi {
                pdfBusy = false
                pdfJob = nil
                status = "PDF export failed: \(text)"
            }
        case .history(let data, let files):
            restoreHistory(data, files)
        case .setupStatus, .setupResult, .setupProgress:
            handleSetup(ev)
        case .progression(let o):
            if o.scope == "extend" {
                extendChordOptions.append(o)
                status = "Chords \(o.index) ready"
            } else {
                progressionOptions.append(o)
                status = "Progression \(o.index) ready"
            }
        case .progressionsDone(let scope):
            busy = false
            if scope == "extend" {
                status = "Listen to the options and use the one you like, or edit the chords yourself."
                break
            }
            selectedProgID = progressionOptions.count == 1 ? progressionOptions.first?.id : nil
            if let only = selectedProgression { motifProgression = only.progression }
            record("Progression", "\(progressionOptions.count) option\(progressionOptions.count == 1 ? "" : "s")")
            status = progressionOptions.count == 1 ? "Chords ready. Listen, then write the motif to them."
                                                   : "Listen to the progressions and pick the one you like, then write the motif to it."
        case .melodiesDone:
            busy = false
            if restoringHistory {          // opening a saved session: its history was just put back, no new step
                restoringHistory = false
            } else if let label = editLabel {
                editLabel = nil
                selectedID = candidates.first?.id
                record(label, "\(candidates.count) option\(candidates.count == 1 ? "" : "s")")
                status = candidates.count == 1 ? "Done. The sheet music shows the change. Edit again, or add the accompaniment."
                                               : "Pick the version you like, edit again, or add the accompaniment."
                if let c = candidates.first { ensureSheet(c.url) }
            } else if expandJustRan {
                expandJustRan = false
                selectedID = candidates.first?.id     // so Expand can go straight on from it; click another to switch
                record(lastExpandLabel.isEmpty ? "Expanded by \(Int(lastExpandBars)) bars" : lastExpandLabel, "\(candidates.count) options")
                status = "Option 1 is selected. Pick the one you like, then expand again or add the accompaniment."
            } else {
                copySettingsToExpansion()
                record("Motifs", "\(candidates.count) option\(candidates.count == 1 ? "" : "s")")
                status = candidates.count == 1 ? "Motif ready — extend it, edit it, or generate again."
                                               : "Pick the melody you like, or generate new options."
            }
        case .mix(let path, let channels):
            gotMix(path, channels)
        case .editSuggestion(let bars, let reason, let targets):
            editSuggestion = EditSuggestion(bars: bars, reason: reason, targets: targets)
        case .partCandidate(let c):
            partOptions.append(c)
            status = "\(partInstrument.name) option \(c.index) ready"
        case .partsDone:
            busy = false
            record("\(partInstrument.name) options", "\(partOptions.count) to choose from")
            status = "Choose the \(partInstrument.name.lowercased()) part you like, then approve it — or generate new options."
        case .partApproved(let url, let notes, let programs, let layers):
            busy = false
            if let i = candidates.firstIndex(where: { $0.id == selectedID }) {
                partHistory.append(PartStep(before: candidates[i], label: pendingPartLabel))
                candidates[i] = candidates[i].with(url: url, notes: notes, programs: programs, layers: layers)
            }
            partOptions = []
            selectedPartID = nil
            record(pendingPartLabel, layerNames.joined(separator: "; "))
            status = "\(pendingPartLabel). Add another instrument, take some bars out, or change the melody or singing."
            ensureSheet()
            play(url)
        case .done(_, let full, let notes, let programs, let layers):
            busy = false
            if let full, let p = pendingEnrich, let i = candidates.firstIndex(where: { $0.id == p.before.id }) {
                if p.rerolled { _ = partHistory.popLast() }
                partHistory.append(PartStep(before: p.before, label: Self.enrichLabel))
                candidates[i] = p.before.with(url: full, notes: notes, programs: programs, layers: layers)
                pendingEnrich = nil
                record("Enriched", "\(notes.count) notes")
                ensureSheet()
                status = "Done — \(notes.count) notes. Press Play, or re-roll the accompaniment."
                play(full)
            }
        }
    }

    // MARK: Lyrics (demo): a melody with one note per syllable, sung by SoulX-Singer

    @Published var lyrics = ""
    @Published var showLyrics = false
    @Published var vocalURL: URL?
    /// The sung version of a melody file (the voice mixed with its backing), by the melody's path. The main Play uses it
    /// while it is newer than the file, so an edit or a new part falls back to the MIDI until it is sung again.
    @Published private(set) var sungAudio: [URL: URL] = [:]
    @Published var playSung = true
    private var singingFor: URL?
    private var audioPlayer: AVAudioPlayer?
    /// The sung audio that goes with this melody file, if it is there and not older than the file.
    func sungVersion(of url: URL) -> URL? {
        guard playSung, let wav = sungAudio[url] else { return nil }
        let fm = FileManager.default
        guard let a = try? fm.attributesOfItem(atPath: wav.path)[.modificationDate] as? Date,
              let b = try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, a >= b else { return nil }
        return wav
    }
    var hasSungAudio: Bool { displayURL.map { sungVersion(of: $0) != nil } ?? false }
    @Published var vocalPlaying = false
    @Published var singers = Singers()           // who sings the motif (each extension has its own: expandSingers)
    /// What the backend is told about who sings: the lead, any others (in the order of the list), and how.
    func singerFields(_ s: Singers) -> [String: Any] {
        ["voice": s.lead, "voices": voiceChoices.map(\.key).filter { s.extras.contains($0) && $0 != s.lead }, "harmony": s.harmonize]
    }
    @Published var voiceChoices: [(key: String, name: String)] = [("en", "Singer A"), ("zh", "Singer B")]
    @Published var showAddVoice = false

    private static func shortVoiceName(_ n: String) -> String {
        switch n {
        case let s where s.hasPrefix("Singer A"): return "Singer A"
        case let s where s.hasPrefix("Singer B"): return "Singer B"
        default: return n
        }
    }

    /// Makes a new singer from a recording of a voice singing alone (the backend works out its words and notes).
    func addVoice(_ file: URL, name: String, language: String) {
        guard ready, !busy else { return }
        busy = true
        status = "Making the voice “\(name)” from the recording (about a minute)…"
        send(["cmd": "voice_add", "path": file.path, "name": name, "language": language])
    }
    private var vocalPlayer: AVAudioPlayer?

    @Published var lyricsInfo = ""              // what the last check said about the lyrics
    @Published var lyricsOK = false
    var hasLyrics: Bool { !lyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// How many bars each lyric line takes: 0 is automatic (about four syllables a bar); "[2]" after a line overrides it.
    @Published var lineBars = 0
    private var lyricsCheckBusy = false          // the Check lyrics button is waiting for its answer
    private var lyricsCheckWork: DispatchWorkItem?

    func checkLyrics() {
        guard ready, !busy, hasLyrics else { return }
        busy = true
        lyricsCheckBusy = true
        lyricsInfo = "Checking…"
        send(["cmd": "lyrics_check", "lyrics": lyrics, "line_bars": lineBars])
    }

    /// Re-checks the lyrics a moment after typing stops (or the bars setting changes), so the box shows each line's syllables
    /// and the bars it will get. Skipped while something is being generated.
    func scheduleLyricsCheck() {
        lyricsCheckWork?.cancel()
        guard hasLyrics else { lyricsInfo = ""; return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.ready, !self.busy, self.hasLyrics else { return }
            self.send(["cmd": "lyrics_check", "lyrics": self.lyrics, "line_bars": self.lineBars])
        }
        lyricsCheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    /// Sings the lyric lines the chosen melody was written to.
    func singSelected() {
        guard ready, !busy, let c = selected else { return }
        stopVocal()
        vocalURL = nil
        singingFor = c.url
        busy = true
        status = "Singing the chosen melody (about 15 seconds per line)…"
        var req: [String: Any] = ["cmd": "lyrics_sing", "source_midi": c.url.path, "voice": singers.lead]
        req["backing_midi"] = c.url.path   // the accompaniment so far, and any part of the melody for another instrument
        send(req)
    }

    /// One audio file of the voice with the accompaniment behind it, rendered offline with the same sound bank as playback.
    private func mixVocal(_ voiceFile: URL, with backing: URL) {
        status = "Mixing the voice with the accompaniment…"
        busy = true
        let out = voiceFile.deletingPathExtension().appendingPathExtension("mix.wav")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try MixRender.mix(midi: backing, voice: voiceFile, bank: Self.soundBank, to: out) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success:
                    self.vocalURL = out
                    if let m = self.singingFor { self.sungAudio[m] = out }
                    self.status = "Mixed: \(out.lastPathComponent)"
                case .failure(let e):
                    self.status = "Couldn't mix the voice with the accompaniment (\(e.localizedDescription)); playing the voice alone."
                }
                self.playVocal()
            }
        }
    }

    func playVocal() {
        guard let url = vocalURL else { return }
        stop()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            AudioDevices.shared.route(p)
            vocalPlayer = p
            p.prepareToPlay()
            p.play()
            vocalPlaying = true
            DispatchQueue.main.asyncAfter(deadline: .now() + p.duration + 0.2) { [weak self] in
                if self?.vocalPlayer === p, !p.isPlaying { self?.vocalPlaying = false }
            }
        } catch { status = "Couldn't play the voice: \(error.localizedDescription)" }
    }

    func stopVocal() { vocalPlayer?.stop(); vocalPlaying = false }

    func send(_ request: [String: Any]) {
        do { try backend.send(request) } catch {
            busy = false
            status = "Failed to send request: \(error.localizedDescription)"
        }
    }

    // MARK: Sessions

    /// A rename moves the session folder, so every file URL we hold has to move with it.
    private func remap(from old: URL, to new: URL) {
        // match whole path components, so renaming "x" doesn't also move a sibling folder called "x-2"
        func moved(_ u: URL) -> URL {
            let o = old.standardizedFileURL.path
            guard u.path == o || u.path.hasPrefix(o + "/") else { return u }
            return URL(fileURLWithPath: new.path + u.path.dropFirst(o.count))
        }
        stop()
        func movedCandidate(_ c: Candidate) -> Candidate {
            Candidate(id: c.id, index: c.index, url: moved(c.url), tempo: c.tempo, sig: c.sig, score: c.score,
                      notes: c.notes, programs: c.programs, layers: c.layers)
        }
        candidates = candidates.map(movedCandidate)
        partOptions = partOptions.map {
            PartCandidate(id: $0.id, index: $0.index, url: moved($0.url), program: $0.program, channel: $0.channel,
                          added: $0.added, label: $0.label, notes: $0.notes, programs: $0.programs)
        }
        partHistory = partHistory.map { PartStep(before: movedCandidate($0.before), label: $0.label) }
        sheetPages = [:]
        sheetErrors = [:]
        sheetLoading = []
        ensureSheet()
    }

    private func clearWork() {
        stop()
        playFromBar = 0
        chordBars = []
        chordsFor = nil
        editing = false
        editSuggestion = nil
        expansionHistory = []
        candidates = []
        selectedID = nil
        partOptions = []
        selectedPartID = nil
        partHistory = []
        sheetPages = [:]
        sheetErrors = [:]
        sheetLoading = []
        log = ""
    }

    /// Commit the name typed in the session field. Before the first generation this just sets the name the
    /// session will be created with; afterwards it renames the folder.
    static func defaultSessionName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return "Session " + f.string(from: Date())
    }

    func renameSession() {
        let name = sessionName.trimmingCharacters(in: .whitespaces)
        guard ready, !busy, !name.isEmpty else { return }
        send(["cmd": "session_rename", "name": name])
    }

    func newSession() {
        guard ready, !busy else { return }
        clearWork()
        resetHistory()
        step = 1
        sessionName = Self.defaultSessionName()
        status = "New session. Describe a motif and press Generate motifs."
        send(["cmd": "session_new"])
    }

    func openSession(_ info: SessionInfo) {
        guard ready, !busy, info.path != sessionURL else { return }
        clearWork()
        resetHistory()
        step = 1
        status = "Opening \(info.name)…"
        send(["cmd": "session_open", "path": info.path.path])
    }

    func revealSession() {
        if let url = sessionURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    // MARK: Stage 1

    func generateMelodies() {
        guard ready, !busy, hasPrompt else { return }
        clearWork()
        busy = true
        bpmText = String(bpm)  // show the value actually used
        status = "Composing \(Int(optionCount)) motif options…"
        send([
            "cmd": "melodies", "prompt": effectivePrompt, "bars": Int(bars), "program": instrument.program,
            "sig": sig, "bpm": bpm, "resolve": resolveEnding, "phrasing": phrasing,
            "key": keyChoice.map { [$0.tonic, keyMode] as [Any] } ?? [], "mode": keyMode, "complexity": Int(complexity), "llm": llm,
            "count": Int(optionCount), "session_name": sessionName,
            "sliders": sliderValues, "lyrics": lyrics, "line_bars": lineBars, "progression": motifProgression, "modes": motifModes,
        ].merging(singerFields(singers)) { $1 })
    }

    func importMIDI() {
        guard ready, !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["mid", "midi"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.message = "Choose a MIDI file to use as the melody"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        clearWork()
        busy = true
        status = "Importing \(url.lastPathComponent)…"
        send(["cmd": "import", "path": url.path, "session_name": sessionName])
    }

    func select(_ c: Candidate) {
        guard !busy else { return }
        if selectedID != c.id {
            editing = false
            extendChordOptions = []
            selectedID = c.id
            partOptions = []
            selectedPartID = nil
            partHistory = []     // Undo of a part only goes back within the option it was added to
            ensureSheet()
        }
        refreshCurrentEntry()
    }

    // MARK: History: every step taken in this session, each one a place to go back to

    @Published var discarded: Set<String> = []       // options thrown away: hidden everywhere, the files stay in the session folder
    var restoringHistory = false
    @Published var history: [HistoryEntry] = []
    @Published var currentEntryID: UUID?

    func snapshot() -> Snapshot {
        Snapshot(progressions: progressionOptions, selectedProgID: selectedProgID,
                 candidates: candidates, selectedID: selectedID, partOptions: partOptions,
                 selectedPartID: selectedPartID, partHistory: partHistory, expansionHistory: expansionHistory)
    }

    private func record(_ title: String, _ detail: String = "") {
        let e = HistoryEntry(title: title, detail: detail, time: Date(), snapshot: snapshot(), panel: panelState())
        history.append(e)
        currentEntryID = e.id
        saveHistory()
    }

    /// Choosing an option is not a step of its own, but the step it happened in should remember it.
    func refreshCurrentEntry() {
        guard let id = currentEntryID, let i = history.firstIndex(where: { $0.id == id }) else { return }
        history[i].snapshot = snapshot()
        saveHistory()
    }

    private func resetHistory() {
        progressionOptions = []
        selectedProgID = nil
        discarded = []
        history = []
        currentEntryID = nil
    }

    /// Go back to how things were after a step. Later steps stay in the list, and whatever you do next is added after them.
    func goBack(to entry: HistoryEntry) {
        guard !busy, entry.id != currentEntryID else { return }
        stop()
        editing = false
        editSuggestion = nil
        let s = entry.snapshot
        progressionOptions = s.progressions
        selectedProgID = s.selectedProgID
        candidates = s.candidates
        selectedID = s.selectedID
        partOptions = s.partOptions
        selectedPartID = s.selectedPartID
        partHistory = s.partHistory
        expansionHistory = s.expansionHistory
        expandJustRan = false
        currentEntryID = entry.id
        applyPanel(entry.panel)
        status = "Back to: \(entry.title). Carry on from here."
        ensureSheet()
        saveHistory()
    }

    // MARK: Stage 2: expand the melody

    func expandMelody() {
        guard canExpand, let c = selected else { return }
        stop()
        expansionHistory.append((candidates, selectedID))
        candidates = []
        selectedID = nil
        expandJustRan = true
        lastExpandBars = expandBars
        lastExpandLabel = ""
        busy = true
        status = "Expanding the melody by \(Int(expandBars)) bars…"
        send([
            "cmd": "expand", "source_midi": c.url.path, "bars": Int(expandBars), "engine": expandEngine,
            "count": Int(expandCount), "size": size, "llm": llm, "complexity": Int(expandComplexity),
            "sliders": expandSliderValues, "direction": effectiveDirection, "resolve": expandResolve, "phrasing": expandPhrasing,
            "lyrics": lyrics, "line_bars": lineBars, "program": expandInstrument.program, "chords": expandInstrument.chords,
            "progression": effectiveExpandProgression, "modes": modifyExpandChords ? expandModes : "",
        ].merging(singerFields(expandSingers)) { $1 })
    }

    /// Ask for the chords of the piece on show (the chord strip); it answers with a `chords` event.
    func loadChords() {
        guard let url = displayURL else { chordBars = []; chordsFor = nil; return }
        send(["cmd": "chords", "source_midi": url.path])
    }

    /// Change one bar's chords (one chord, or two separated by a space for a change at the half bar).
    func setChord(bar: Int, text: String) {
        guard let url = displayURL, bar < chordBars.count else { return }
        var all = chordBars.map { $0.map(\.symbol) }
        all[bar] = text.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        if all[bar].isEmpty { return }
        send(["cmd": "set_chords", "source_midi": url.path, "bars_chords": all])
    }

    /// Give one bar a mode of its own ("" = back to the piece's mode).
    func setMode(bar: Int, mode: String) {
        guard let url = displayURL, bar < chordBars.count else { return }
        var all = chordModes + Array(repeating: "", count: max(0, chordBars.count - chordModes.count))
        all[bar] = mode
        send(["cmd": "set_modes", "source_midi": url.path, "bar_modes": all])
    }

    /// Copy bars of the melody (with its singing, lyrics and accompaniment) onto the end.
    func repeatMelody() {
        guard canExpand, let c = selected else { return }
        stop()
        let r = repeatBars
        expansionHistory.append((candidates, selectedID))
        candidates = []
        selectedID = nil
        expandJustRan = true
        lastExpandLabel = "Repeated bars \(r.from)–\(r.to)" + (repeatTimes > 1 ? " ×\(repeatTimes)" : "")
        busy = true
        status = "Copying bars \(r.from)–\(r.to) onto the end…"
        send(["cmd": "repeat", "source_midi": c.url.path, "from_bar": r.from, "to_bar": r.to, "times": repeatTimes])
    }

    /// Go back to the options (and the choice) from before the last expansion.
    func undoExpansion() {
        guard !busy, let last = expansionHistory.popLast() else { return }
        stop()
        candidates = last.candidates
        selectedID = last.selectedID
        record("Undid the expansion")
        status = "Back to the melody before the expansion."
    }

    // MARK: Stage 3: edit the melody

    private static func editNotes(of c: Candidate, part: String) -> [EditNote] {
        let k = Double(c.tempo) / 60
        return c.notes.filter { part == "vocal" ? $0.channel == vocalChannel : ($0.channel != 9 && $0.channel != vocalChannel) }.sorted { $0.start < $1.start }.map {
            EditNote(pitch: $0.pitch, start: (($0.start * k) * 4).rounded() / 4, dur: max((($0.end - $0.start) * k * 4).rounded() / 4, 0.25))
        }
    }

    /// Beats in a bar of the chosen melody (6/8 counts as 3 quarter notes).
    var beatsPerBar: Double {
        let p = (selected?.sig ?? "4/4").split(separator: "/").compactMap { Double($0) }
        return p.count == 2 ? p[0] * 4 / p[1] : 4
    }

    func beginEditing() {
        guard canEdit, let c = selected else { return }
        stop()
        editNotes = Self.editNotes(of: c, part: editPartName)
        editSelected = nil
        editSuggestion = nil
        viewMode = .roll
        editing = true
        status = "Editing by hand. Save changes when you are done; the sheet music is redrawn from the saved melody."
    }

    func cancelEditing() {
        editing = false
        status = "Edit discarded."
    }

    /// Write the hand-edited melody as a new version. The sheet music is engraved again from the new file.
    func saveEditing() {
        guard ready, !busy, let c = selected, !editNotes.isEmpty else { return }
        editing = false
        guard editDirty else { status = "Nothing was changed."; return }
        startEdit(label: "Edited by hand")
        busy = true
        status = "Saving your edit…"
        send(["cmd": "save_edit", "source_midi": c.url.path, "part": editPartName,
              "notes": editNotes.sorted { $0.start < $1.start }.map { [$0.pitch, $0.start, $0.dur] as [Any] }])
    }

    private func startEdit(label: String) {
        stop()
        expansionHistory.append((candidates, selectedID))
        candidates = []
        selectedID = nil
        editLabel = label
    }

    /// Bar lines are drawn while a single melody is shown (not the accompanied piece or a part audition).
    var barsShown: Bool { selected != nil && selectedPart == nil }
    var secondsPerBar: Double { beatsPerBar * 60 / Double(max(selected?.tempo ?? 120, 1)) }

    /// The bar playing starts from (1-based; 0 = the beginning). Kept as a bar, not a time, so it stays put when a change
    /// makes a new file, and across options with other tempi. Set by clicking a bar number in the roll.
    @Published var playFromBar = 0

    func playStartSeconds(tempo: Int) -> Double {
        playFromBar > 0 ? Double(playFromBar - 1) * beatsPerBar * 60 / Double(max(tempo, 1)) : 0
    }
    var playStartSeconds: Double { playStartSeconds(tempo: selected?.tempo ?? 120) }

    /// Click a bar number: start playing from that bar; the same bar again (or 0) clears it. While playing, jumps there.
    func setPlayFrom(_ bar: Int) {
        playFromBar = bar == playFromBar ? 0 : max(bar, 0)
        if let url = playingURL, url == displayURL { play(url, from: playStartSeconds) }
    }
    var chosenBars: Set<Int> { step == 4 ? singChosen : Set(barsFromText(editBarsText)) }

    /// Step 5: the bars to sing, picked in the roll (one run of neighbouring bars).
    @Published var singChosen: Set<Int> = []
    var singRange: (from: Int, to: Int)? { singChosen.isEmpty ? nil : (singChosen.min()!, singChosen.max()!) }
    /// A click adds a bar next to the run, takes one off its end, or starts a new run.
    func toggleSingBar(_ bar: Int) {
        guard let r = singRange else { singChosen = [bar]; return }
        if singChosen.contains(bar) { if bar == r.from || bar == r.to { singChosen.remove(bar) } else { singChosen = [bar] } }
        else if (bar == r.from - 1 || bar == r.to + 1) && singChosen.count < 16 { singChosen.insert(bar) }   // 16 bars at a time at most
        else { singChosen = [bar] }
    }
    func clickBar(_ bar: Int) { step == 4 ? toggleSingBar(bar) : toggleBar(bar) }

    /// Click a bar to choose it or drop it; the Bars box always shows the choice.
    func toggleBar(_ bar: Int) {
        var bars = chosenBars
        if bars.contains(bar) { bars.remove(bar) } else { bars.insert(bar) }
        var parts: [String] = [], run: [Int] = []
        func flush() { if let f = run.first, let l = run.last { parts.append(f == l ? "\(f)" : "\(f)-\(l)") }; run = [] }
        for b in bars.sorted() { if let l = run.last, b != l + 1 { flush() }; run.append(b) }
        flush()
        editBarsText = parts.joined(separator: ", ")
    }

    /// "2-3, 5" -> [2, 3, 5]
    private func barsFromText(_ text: String) -> [Int] {
        var out = Set<Int>()
        for part in text.split(whereSeparator: { ",; ".contains($0) }) {
            let ends = part.split(whereSeparator: { "-–".contains($0) }).compactMap { Int($0) }
            if ends.count == 2, ends[0] <= ends[1], ends[1] - ends[0] < 64 { out.formUnion(ends[0]...ends[1]) }
            else if ends.count == 1 { out.insert(ends[0]) }
        }
        return out.sorted()
    }

    /// Ask the LLM to change the bars in the Bars box and nothing else. Only when the box is empty are the bars read, by
    /// code, from the sentence ("measure 2"); the box always wins over the wording.
    func editWithLLM(extraBars: [Int] = []) {
        guard ready, canEdit, let c = selected else { return }
        let instruction = editRequest?.instruction ?? editInstruction
        let source = editRequest?.source ?? c.url
        let bars = extraBars.isEmpty ? barsFromText(editBarsText) : extraBars
        editRequest = (source, instruction, bars)
        guard !instruction.trimmingCharacters(in: .whitespaces).isEmpty || !bars.isEmpty else {
            status = "Say what to change, and which bars (for example \"measure 2 should lead into measure 3\")."
            return
        }
        editing = false
        editSuggestion = nil
        startEdit(label: "Edited with the LLM")
        busy = true
        status = "Rewriting only the bars you named…"
        send(["cmd": "edit", "source_midi": source.path, "instruction": instruction, "bars": bars, "part": editPartName,
              "count": Int(editCount), "llm": llm, "complexity": Int(complexity)])
    }

    /// Step 5: write a sung line over the chosen melody, to the next lyric lines, in the bars asked for.
    func generateSinging() {
        guard canExpand, let c = selected, hasLyrics else { return }
        startEdit(label: singRange.map { "Added singing, bars \($0.from)–\($0.to)" } ?? "Added singing")
        singChosen = []
        busy = true
        status = "Writing the singing…"
        send([
            "cmd": "sing_part", "source_midi": c.url.path, "lyrics": lyrics, "line_bars": lineBars,
            "bars": singRange.map { $0.to - $0.from + 1 } ?? Int(singBars), "start_bar": singRange?.from ?? Int(singStart),
            "count": Int(singCount), "llm": llm, "complexity": Int(complexity),
        ].merging(singerFields(singSingers)) { $1 })
    }

    func startLLMEdit() {
        editRequest = nil
        editWithLLM()
    }

    /// The user agrees that the extra bars may change too: take back the answer that left them alone and run it again.
    func allowSuggestedBars() {
        guard let sug = editSuggestion, editRequest != nil, !busy else { return }
        if let last = expansionHistory.popLast() {
            candidates = last.candidates
            selectedID = last.selectedID
        }
        editWithLLM(extraBars: Array(Set(sug.targets + sug.bars)).sorted())
    }

    func declineSuggestedBars() {
        editSuggestion = nil
    }

    // MARK: Stage 4: accompaniment

    /// Step 6: let the music model add a whole ensemble around the piece so far (the melody, the singing and any parts
    /// approved in step 5). Pressing it again starts from the piece as it was before the enrichment.
    func addAccompaniment() {
        guard ready, !busy, let chosen = selected else { return }
        stop()
        let rerolling = isEnriched
        let c = rerolling ? (partHistory.last?.before ?? chosen) : chosen
        pendingEnrich = (c, rerolling)
        partOptions = []
        selectedPartID = nil
        busy = true
        status = "Enriching the piece…"
        send([
            "cmd": "orchestrate", "source_midi": c.url.path, "ensemble": Int(ensemble), "size": size,
            "dynamics": Int(accompDynamics),
        ])
    }

    /// Engrave whatever the main view is showing, once, when the sheet music view is on.
    func ensureSheet() {
        guard viewMode == .sheet, let url = displayURL else { return }
        ensureSheet(url)
    }

    /// Engrave one file now, whichever view is showing, so its sheet music is waiting (used for freshly edited melodies).
    func ensureSheet(_ url: URL) {
        guard ready,
              sheetPages[url] == nil, !sheetLoading.contains(url), sheetErrors[url] == nil else { return }
        sheetLoading.insert(url)
        send(["cmd": "notation", "path": url.path, "title": displayTitle])
    }

    // MARK: Stage 2, one instrument at a time

    func generatePartOptions() {
        guard ready, !busy, let source = currentPieceURL, !partInstrumentTaken else { return }
        stop()
        busy = true
        partOptions = []
        selectedPartID = nil
        directionNote = ""
        let bars = partBars
        status = "Writing \(Int(partOptionCount)) \(partInstrument.name.lowercased()) options for bars \(bars.from)–\(bars.to)…"
        send([
            "cmd": "add_part", "source_midi": source.path, "program": partInstrument.program,
            "from_bar": bars.from, "to_bar": bars.to,
            "count": Int(partOptionCount), "size": size,
            "dynamics": Int(accompDynamics),
            "texture": partInstrument.texture, "style": pianoStyle, "direction": partDirection,
        ])
    }

    func selectPart(_ c: PartCandidate) {
        guard !busy else { return }
        selectedPartID = c.id
        refreshCurrentEntry()
        ensureSheet()
    }

    func approvePart() {
        guard ready, !busy, let c = selectedPart else { return }
        stop()
        busy = true
        let bars = partBars
        pendingPartLabel = "Added \(partInstrument.name.lowercased()), bars \(bars.from)–\(bars.to)"
        status = "\(pendingPartLabel)…"
        send(["cmd": "approve_part", "path": c.url.path, "label": partInstrument.name])
    }

    /// Take the accompaniment out of some bars (every instrument, or one), so that the melody and the singing stand alone.
    func clearBars(from: Int, to: Int, program: Int? = nil) {
        guard ready, !busy, let c = selected else { return }
        stop()
        busy = true
        let what = program.map { Instrument.partName($0).lowercased() } ?? "the accompaniment"
        pendingPartLabel = "Took \(what) out of bars \(from)–\(to)"
        status = "\(pendingPartLabel)…"
        partOptions = []
        selectedPartID = nil
        var req: [String: Any] = ["cmd": "clear_bars", "source_midi": c.url.path, "from_bar": from, "to_bar": to]
        if let program { req["programs"] = [program] }
        send(req)
    }

    /// Go back to the option as it was before the last change to the accompaniment.
    func undoPart() {
        guard !busy, let step = partHistory.popLast(), let i = candidates.firstIndex(where: { $0.id == step.before.id }) else { return }
        stop()
        candidates[i] = step.before
        partOptions = []
        selectedPartID = nil
        record("Undid: \(step.label.lowercased())")
        status = "Undid: \(step.label.lowercased())."
        ensureSheet()
    }

    // MARK: Edit in a notation app

    private func musicXMLURL(for midi: URL) -> URL { midi.deletingPathExtension().appendingPathExtension("musicxml") }

    /// Open the score's MusicXML in whatever app handles it (MuseScore, Dorico, Sibelius...), engraving first if needed.
    func openInNotationApp() {
        guard let midi = displayURL else { return }
        if FileManager.default.fileExists(atPath: musicXMLURL(for: midi).path) {
            openMusicXML(for: midi)
        } else {
            pendingOpen = midi
            status = "Preparing the score…"
            send(["cmd": "notation", "path": midi.path, "title": displayTitle])
        }
    }

    private func openMusicXML(for midi: URL) {
        let xml = musicXMLURL(for: midi)
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: xml) else {
            status = "No app is set up to open MusicXML. Install MuseScore Studio (free, musescore.org), then try again."
            NSWorkspace.shared.activateFileViewerSelecting([xml])
            return
        }
        NSWorkspace.shared.open([xml], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        status = "Opened in \(app.deletingPathExtension().lastPathComponent)."
    }

    // MARK: PDF export

    /// Ask where to save, have the backend lay the score out on A4 pages, then print those pages to PDF.
    func exportPDF() {
        guard ready, !pdfBusy, let midi = displayURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = midi.deletingPathExtension().lastPathComponent + ".pdf"
        panel.directoryURL = midi.deletingLastPathComponent()
        panel.message = "Save the sheet music as a PDF"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        pdfJob = (midi, dest)
        pdfBusy = true
        status = "Preparing PDF…"
        send(["cmd": "notation", "path": midi.path, "title": displayTitle, "paged": true])
    }

    private func writePDF(html: URL, to destination: URL) {
        let exporter = PDFExporter()
        self.exporter = exporter
        Task {
            do {
                try await exporter.export(html: html, to: destination)
                status = "Saved \(destination.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                status = "PDF export failed: \(error.localizedDescription)"
            }
            pdfBusy = false
            pdfJob = nil
            self.exporter = nil
        }
    }

    // MARK: Mixer: the volume of each instrument, kept in the MIDI file itself

    @Published var mix: [MixChannel] = []
    private var mixURL: URL?
    private var volumeWork: DispatchWorkItem?
    private var resumeAt: Double?       // where to carry on playing once a changed volume has been written to the file

    /// Ask for the volumes of whatever the main view is showing (called when that changes).
    func loadMix() {
        guard ready, let url = displayURL else { mix = []; mixURL = nil; return }
        guard url != mixURL else { return }
        mix = []
        send(["cmd": "mix_info", "path": url.path])
    }

    func setVolume(_ channel: Int, _ volume: Int) {
        guard let url = displayURL, let i = mix.firstIndex(where: { $0.channel == channel }) else { return }
        mix[i].volume = volume
        volumeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.playingURL == url { self.resumeAt = self.playhead }
            self.send(["cmd": "set_volume", "path": url.path, "channel": channel, "volume": volume])
        }
        volumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)    // one write when the slider stops moving
    }

    private func gotMix(_ path: URL, _ channels: [MixChannel]) {
        if path == displayURL { mix = channels; mixURL = path }
        if let at = resumeAt, path == playingURL {                 // the file changed under the player: carry on from where it was
            resumeAt = nil
            play(path, from: at)
        }
    }

    // MARK: Playback

    func play(_ url: URL, from position: Double = 0) {
        stop()
        if let wav = sungVersion(of: url) {
            do {
                let p = try AVAudioPlayer(contentsOf: wav)
                AudioDevices.shared.route(p)
                p.currentTime = position
                p.prepareToPlay()
                p.play()
                audioPlayer = p
                playingURL = url
                timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let s = self, let ap = s.audioPlayer else { return }
                        if ap.isPlaying { s.playhead = ap.currentTime } else { s.stop() }
                    }
                }
                return
            } catch { status = "Couldn't play the sung version (\(error.localizedDescription)); playing the MIDI." }
        }
        do {
            let p = try MidiPlayer(contentsOf: url, soundBankURL: Self.soundBank)
            p.prepareToPlay()
            p.currentPosition = position
            player = p
            playingURL = url
            p.play { [weak self] in
                DispatchQueue.main.async { self?.finishedPlaying() }
            }
            timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { if let s = self, let pl = s.player { s.playhead = pl.currentPosition } }
            }
        } catch {
            status = "Playback failed: \(error.localizedDescription)"
        }
    }

    func stop() {
        player?.stop()
        player = nil
        audioPlayer?.stop()
        audioPlayer = nil
        finishedPlaying()
    }

    private func finishedPlaying() {
        timer?.invalidate()
        timer = nil
        playingURL = nil
        playhead = 0
    }

    func reveal() {
        if let url = displayURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// A copy of a MIDI file named after the session and the option ("My song – Option 2.mid"), because Logic names
    /// the region after the file. Dragging it out of the app, or out of the plugin, gives a region that can be edited.
    func dragFile(for url: URL, label: String) -> URL {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let clean = { (s: String) in s.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("composer-drag", isDirectory: true)
        let copy = dir.appendingPathComponent("\(clean(sessionName)) – \(clean(label)).mid")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: url, to: copy)
            return copy
        } catch {
            return url
        }
    }

    func dragProvider(for url: URL, label: String) -> NSItemProvider {
        NSItemProvider(contentsOf: dragFile(for: url, label: label)) ?? NSItemProvider()
    }
}

enum Lyrics { static let maxSingers = 4 }      // lyrics.MAX_SINGERS
