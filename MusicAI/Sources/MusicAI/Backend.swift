import Foundation

struct Note: Identifiable {
    let id = UUID()
    let channel: Int, pitch: Int
    let start: Double, end: Double
}

/// One melody option produced by stage 1 (or an imported file).
struct Candidate: Identifiable {
    var id = UUID()
    let index: Int
    let url: URL
    let tempo: Int
    let sig: String
    let score: Double?
    let notes: [Note]
    var programs: [Int] = []   // General MIDI program of each instrument in the file (128 = drums)
    var layers: [Layer] = []   // the accompaniment instruments added in step 4 or 5, and the bars each plays in
    var duration: Double { notes.map(\.end).max() ?? 0 }

    /// The same option with another file behind it (parts added, or taken out): it keeps its place in the list.
    func with(url: URL, notes: [Note], programs: [Int], layers: [Layer]) -> Candidate {
        Candidate(id: id, index: index, url: url, tempo: tempo, sig: sig, score: score, notes: notes, programs: programs, layers: layers)
    }
}

/// One accompaniment instrument of a piece, and the bars it plays in (first to last; it may rest in between).
struct Layer: Equatable {
    let program: Int
    let from: Int
    let to: Int
}

/// One option for the instrument being added in "one at a time" mode: the whole piece with that part included.
struct PartCandidate: Identifiable {
    var id = UUID()
    let index: Int
    let url: URL
    let program: Int
    let channel: Int          // the new part's MIDI channel, so it can be highlighted
    let added: Int            // how many notes the new part has
    var label = ""            // e.g. "Arpeggios" for the piano chords entry
    let notes: [Note]
    let programs: [Int]
}

/// One instrument's volume (MIDI controller 7, 0...127) in a MIDI file.
struct MixChannel: Identifiable {
    let channel: Int
    let name: String
    var volume: Int
    let notes: Int
    var id: Int { channel }
}

/// A saved session folder.
struct SessionInfo: Identifiable {
    let name: String
    let path: URL
    let created: String
    let files: Int
    var id: URL { path }
}

/// One chord of a proposed progression: its symbol, its place in the key ("ii7"), its notes, and any notes the key lacks.
struct ProgChord: Identifiable {
    let id = UUID()
    let symbol: String
    let roman: String
    let notes: String
    let outside: [String]
}

/// One proposed chord progression (step 1): the chords, the key they are in, and a MIDI file of them as block chords.
struct ProgOption: Identifiable {
    var id = UUID()
    let index: Int
    let url: URL
    let name: String
    let why: String
    let progression: String          // as text: "Dm7 G7 | Cmaj7 | Am7 | D7"
    let tonic: Int                   // the key's home note, as a pitch class 0-11
    let keyMode: String
    let keyLabel: String
    let bars: [[ProgChord]]
    var scope = "motif"             // "extend": chords for the next bars of a melody, not a step-1 progression
}

enum BackendEvent {
    case ready([String: Double])
    case log(String)
    case candidate(Candidate)
    case melodiesDone
    case progression(ProgOption)
    case setupStatus(data: [String: Any], freeGB: Double)
    case setupResult(item: String, ok: Bool, message: String, models: [String])
    case setupProgress(item: String, done: Double, total: Double)
    case progressionsDone(scope: String)
    case history(data: [String: Any], files: [String: [String: Any]])   // a saved session's steps, and the facts about each file
    case done(melody: URL, full: URL?, notes: [Note], programs: [Int], layers: [Layer])
    case partCandidate(PartCandidate)
    case partsDone
    /// The editing model says these other bars would have to change too; nothing was changed in them.
    case editSuggestion(bars: [Int], reason: String, targets: [Int])
    case partApproved(url: URL, notes: [Note], programs: [Int], layers: [Layer])
    case mix(path: URL, channels: [MixChannel])
    case notation(midi: URL, html: URL, paged: Bool)
    case notationError(midi: URL, text: String)
    case session(name: String, path: URL?, oldPath: URL?)
    case sessions([SessionInfo])
    /// A sung version of the melody (a .wav) has been written.
    case vocal(URL, backing: URL?)
    case voices([(key: String, name: String)])
    case lyricsInfo(text: String, ok: Bool)
    /// The chords of each bar of a melody (one, or two for a change at the half bar), with the notes the mode lacks.
    case chords(path: URL, key: String, bars: [[ChordCell]], modes: [String], labels: [String], modeNames: [String])
    case error(String)
}

/// One chord of a bar, as the chord strip shows it. `outside` lists the notes the melody's mode doesn't have.
struct ChordCell: Identifiable {
    let id = UUID()
    let symbol: String
    let notes: String
    let outside: [String]
    let remark: String
}

/// Owns the long-lived Python process (so the models stay loaded between generations)
/// and speaks JSON lines with it.
final class Backend {
    /// The backend folder inside the app (Composer.app/Contents/Resources/backend) when this is a self-contained build.
    static let bundledBackend: URL? = {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("backend"),
              FileManager.default.fileExists(atPath: dir.appendingPathComponent("backend.py").path) else { return nil }
        return dir
    }()
    /// MUSIC_AI_ROOT (a development checkout) wins; else the backend inside the app; else the usual development folder.
    static let isBundled = ProcessInfo.processInfo.environment["MUSIC_AI_ROOT"] == nil && bundledBackend != nil
    static let projectRoot = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MUSIC_AI_ROOT"] ?? bundledBackend?.path ?? "/Users/Shared/music-ai")
    /// Where a self-contained build keeps what belongs to the user: sessions, added voices and downloaded singing models.
    static let userFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Composer", isDirectory: true)
    static let supportFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Composer", isDirectory: true)

    /// The Python to run: the one inside the app, or the development checkout's own environment.
    static var pythonURL: URL {
        isBundled ? Bundle.main.resourceURL!.appendingPathComponent("python/bin/python3.11")
                  : projectRoot.appendingPathComponent(".venv/bin/python")
    }

    /// The environment the backend starts with: ours, plus where a self-contained build keeps things, plus the user's settings.
    static func environment(extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if isBundled {
            env["MUSIC_AI_OUT"] = userFolder.path
            env["MUSIC_AI_VOICES"] = supportFolder.appendingPathComponent("voices").path
            env["MUSIC_AI_MODELS"] = supportFolder.appendingPathComponent("models").path
            if env["HF_HUB_CACHE"] == nil { env["HF_HUB_CACHE"] = supportFolder.appendingPathComponent("huggingface").path }   // downloaded models
            env["PYTHONDONTWRITEBYTECODE"] = "1"       // the app is signed: nothing may be written into it
            env["PYTHONNOUSERSITE"] = "1"
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "")
        }
        return env.merging(extra) { $1 }
    }

    /// Settings to hand the backend at launch (the hosted-model address and key); set by the app before it starts.
    static var extraEnvironment: () -> [String: String] = { [:] }

    private var process = Process()
    private var stdin = Pipe()
    private var stdout = Pipe()
    private var stderr = Pipe()
    private var buffer = Data()
    /// Bumped on every (re)start so output and exit notices from an old process are ignored.
    private var generation = 0
    private let lock = NSLock()
    private var stderrTail = ""
    var onEvent: ((BackendEvent) -> Void)?

    /// Where the Python process's stderr (library warnings, tracebacks) is kept: ~/Library/Logs/Composer/backend.log
    static let logURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/Composer/backend.log")

    /// Start the Python backend (or start a fresh one after `stop()`).
    func start() throws {
        stop()
        generation += 1
        let gen = generation
        let root = Backend.projectRoot
        let process = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        self.process = process; self.stdin = stdin; self.stdout = stdout; self.stderr = stderr
        buffer = Data()
        lock.lock(); stderrTail = ""; lock.unlock()
        process.executableURL = Backend.pythonURL
        process.arguments = ["-u", "backend.py"]
        process.currentDirectoryURL = root
        process.environment = Backend.environment(extra: Backend.extraEnvironment())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let self, self.generation == gen else { return }
            self.consume(data)
        }
        let logFile = Backend.openLog()
        stderr.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let self else { return }
            try? logFile?.write(contentsOf: data)
            let text = String(decoding: data, as: UTF8.self)
            self.lock.lock()
            self.stderrTail = String((self.stderrTail + text).suffix(2000))
            self.lock.unlock()
        }
        process.terminationHandler = { [weak self] p in
            guard let self, self.generation == gen else { return }
            // the process is gone, so whatever it wrote last may still be sitting in the pipe: read it out now
            stderr.fileHandleForReading.readabilityHandler = nil
            if let rest = try? stderr.fileHandleForReading.readToEnd(), !rest.isEmpty {
                try? logFile?.write(contentsOf: rest)
                self.lock.lock()
                self.stderrTail = String((self.stderrTail + String(decoding: rest, as: UTF8.self)).suffix(2000))
                self.lock.unlock()
            }
            self.lock.lock(); let tail = self.stderrTail; self.lock.unlock()
            let lastLines = tail.split(separator: "\n").suffix(3).joined(separator: " | ")
            self.emit(.error("Python backend exited (status \(p.terminationStatus))."
                             + (lastLines.isEmpty ? "" : " Last output: \(lastLines)")
                             + " Full log: \(Backend.logURL.path)"))
        }
        try process.run()
    }

    private static func openLog() -> FileHandle? {
        let dir = logURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        guard let h = try? FileHandle(forWritingTo: logURL) else { return nil }
        // keep the log from growing without bound: start over once it passes 1 MB
        if let size = try? h.seekToEnd(), size > 1_000_000 { try? h.truncate(atOffset: 0) }
        return h
    }

    /// Stop the process. Its exit is not reported as an error.
    func stop() {
        generation += 1
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }

    /// Send one request object (see backend.py for the commands).
    func send(_ request: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: request)
        data.append(0x0A)
        try stdin.fileHandleForWriting.write(contentsOf: data)
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer = buffer[buffer.index(after: nl)...]
            if let ev = parse(Data(line)) { emit(ev) }
        }
    }

    private func emit(_ ev: BackendEvent) {
        DispatchQueue.main.async { self.onEvent?(ev) }
    }

    static func progOption(_ j: [String: Any]) -> ProgOption {
        let key = j["key"] as? [Any] ?? []
        let bars = (j["bars"] as? [[[String: Any]]] ?? []).map { bar in
            bar.map { ProgChord(symbol: $0["symbol"] as? String ?? "", roman: $0["roman"] as? String ?? "",
                                notes: $0["notes"] as? String ?? "", outside: $0["outside"] as? [String] ?? []) }
        }
        return ProgOption(index: j["index"] as? Int ?? 1, url: URL(fileURLWithPath: j["path"] as? String ?? ""),
                          name: j["name"] as? String ?? "", why: j["why"] as? String ?? "",
                          progression: j["progression"] as? String ?? "", tonic: (key.first as? NSNumber)?.intValue ?? 0,
                          keyMode: key.count > 1 ? key[1] as? String ?? "major" : "major", keyLabel: j["key_label"] as? String ?? "",
                          bars: bars, scope: j["scope"] as? String ?? "motif")
    }

    static func layers(_ raw: Any?) -> [Layer] {
        (raw as? [[String: Any]] ?? []).map {
            Layer(program: $0["program"] as? Int ?? 0, from: $0["from_bar"] as? Int ?? 1, to: $0["to_bar"] as? Int ?? 1)
        }
    }

    static func notes(_ raw: Any?) -> [Note] {
        (raw as? [[Double]] ?? []).filter { $0.count == 4 }.map {
            Note(channel: Int($0[0]), pitch: Int($0[1]), start: $0[2], end: $0[3])
        }
    }

    private func parse(_ line: Data) -> BackendEvent? {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = obj["type"] as? String else { return nil }
        switch type {
        case "ready": return .ready((obj["sliders"] as? [String: Double]) ?? [:])
        case "voices":
            let items = (obj["items"] as? [[String: Any]] ?? []).compactMap { d -> (key: String, name: String)? in
                guard let k = d["key"] as? String, let n = d["name"] as? String else { return nil }
                return (k, n)
            }
            return .voices(items)
        case "lyrics_info": return .lyricsInfo(text: obj["text"] as? String ?? "", ok: obj["ok"] as? Bool ?? false)
        case "vocal":
            let back = obj["backing"] as? String ?? ""
            return .vocal(URL(fileURLWithPath: obj["path"] as? String ?? ""), backing: back.isEmpty ? nil : URL(fileURLWithPath: back))
        case "chords":
            let bars = (obj["bars"] as? [[[String: Any]]] ?? []).map { bar in
                bar.map { ChordCell(symbol: $0["symbol"] as? String ?? "", notes: $0["notes"] as? String ?? "",
                                    outside: $0["outside"] as? [String] ?? [], remark: $0["remark"] as? String ?? "") }
            }
            return .chords(path: URL(fileURLWithPath: obj["path"] as? String ?? ""), key: obj["key"] as? String ?? "", bars: bars,
                           modes: obj["modes"] as? [String] ?? [], labels: obj["labels"] as? [String] ?? [],
                           modeNames: obj["mode_names"] as? [String] ?? [])
        case "log": return .log(obj["text"] as? String ?? "")
        case "error": return .error(obj["text"] as? String ?? "Unknown error")
        case "melodies_done": return .melodiesDone
        case "setup_status": return .setupStatus(data: obj["data"] as? [String: Any] ?? [:], freeGB: (obj["free_gb"] as? NSNumber)?.doubleValue ?? 0)
        case "setup_result":
            return .setupResult(item: obj["item"] as? String ?? "", ok: obj["ok"] as? Bool ?? false, message: obj["message"] as? String ?? "",
                                models: obj["models"] as? [String] ?? [])
        case "setup_progress":
            return .setupProgress(item: obj["item"] as? String ?? "", done: (obj["done"] as? NSNumber)?.doubleValue ?? 0,
                                  total: (obj["total"] as? NSNumber)?.doubleValue ?? 0)
        case "progressions_done": return .progressionsDone(scope: obj["scope"] as? String ?? "motif")
        case "progression": return .progression(Backend.progOption(obj))
        case "history": return .history(data: obj["data"] as? [String: Any] ?? [:], files: obj["files"] as? [String: [String: Any]] ?? [:])
        case "parts_done": return .partsDone
        case "edit_suggestion":
            return .editSuggestion(bars: obj["bars"] as? [Int] ?? [], reason: obj["reason"] as? String ?? "",
                                   targets: obj["targets"] as? [Int] ?? [])
        case "part_candidate":
            return .partCandidate(PartCandidate(
                index: obj["index"] as? Int ?? 0,
                url: URL(fileURLWithPath: obj["path"] as? String ?? ""),
                program: obj["program"] as? Int ?? 0,
                channel: obj["channel"] as? Int ?? -1,
                added: obj["added"] as? Int ?? 0,
                label: obj["label"] as? String ?? "",
                notes: Backend.notes(obj["notes"]),
                programs: obj["programs"] as? [Int] ?? []))
        case "part_approved":
            return .partApproved(url: URL(fileURLWithPath: obj["path"] as? String ?? ""),
                                 notes: Backend.notes(obj["notes"]), programs: obj["programs"] as? [Int] ?? [],
                                 layers: Backend.layers(obj["layers"]))
        case "session":
            let path = obj["path"] as? String ?? "", old = obj["old_path"] as? String ?? ""
            return .session(name: obj["name"] as? String ?? "",
                            path: path.isEmpty ? nil : URL(fileURLWithPath: path),
                            oldPath: old.isEmpty ? nil : URL(fileURLWithPath: old))
        case "sessions":
            let items = (obj["items"] as? [[String: Any]] ?? []).map {
                SessionInfo(name: $0["name"] as? String ?? "", path: URL(fileURLWithPath: $0["path"] as? String ?? ""),
                            created: $0["created"] as? String ?? "", files: $0["files"] as? Int ?? 0)
            }
            return .sessions(items)
        case "mix":
            let chans = (obj["channels"] as? [[String: Any]] ?? []).map {
                MixChannel(channel: $0["channel"] as? Int ?? 0, name: $0["name"] as? String ?? "",
                           volume: $0["volume"] as? Int ?? 100, notes: $0["notes"] as? Int ?? 0)
            }
            return .mix(path: URL(fileURLWithPath: obj["path"] as? String ?? ""), channels: chans)
        case "notation":
            return .notation(midi: URL(fileURLWithPath: obj["midi"] as? String ?? ""),
                             html: URL(fileURLWithPath: obj["html"] as? String ?? ""),
                             paged: obj["paged"] as? Bool ?? false)
        case "notation_error":
            return .notationError(midi: URL(fileURLWithPath: obj["midi"] as? String ?? ""),
                                  text: obj["text"] as? String ?? "Could not engrave this piece")
        case "candidate":
            return .candidate(Candidate(
                index: obj["index"] as? Int ?? 0,
                url: URL(fileURLWithPath: obj["path"] as? String ?? ""),
                tempo: obj["tempo"] as? Int ?? 120,
                sig: obj["sig"] as? String ?? "4/4",
                score: obj["score"] as? Double,
                notes: Backend.notes(obj["notes"]),
                programs: obj["programs"] as? [Int] ?? [],
                layers: Backend.layers(obj["layers"])))
        case "done":
            let melody = URL(fileURLWithPath: obj["melody"] as? String ?? "")
            let full = (obj["full"] as? String).map { URL(fileURLWithPath: $0) }
            return .done(melody: melody, full: full, notes: Backend.notes(obj["notes"]),
                         programs: obj["programs"] as? [Int] ?? [], layers: Backend.layers(obj["layers"]))
        default: return nil
        }
    }
}
