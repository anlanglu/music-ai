import Foundation

/// Step 1, the chord progression: proposed from a mood, key and mode, or typed. The one chosen is what the motif is written to.
extension ViewModel {
    func generateProgressions() {
        guard ready, !busy else { return }
        stop()
        progressionOptions = []
        selectedProgID = nil
        busy = true
        bpmText = String(bpm)
        let typed = progPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        status = "Proposing \(Int(progCount)) chord progression\(Int(progCount) == 1 ? "" : "s")…"
        send(["cmd": "progressions", "prompt": progressionRequest, "text": typed, "bars": Int(progBars), "sig": sig, "bpm": bpm,
              "key": keyChoice.map { [$0.tonic, keyMode] as [Any] } ?? [], "mode": keyMode, "llm": llm,
              "count": Int(progCount), "session_name": sessionName])
    }

    /// Choosing a progression writes it into the chords the motif follows. On Auto the key becomes the progression's own,
    /// so the melody is written in the key the chords are in.
    func selectProgression(_ o: ProgOption) {
        guard !busy else { return }
        selectedProgID = o.id
        motifProgression = o.progression
        if keyChoice == nil {
            keyChoice = KeyChoice.all.first { $0.tonic == o.tonic }
            keyMode = o.keyMode
        }
        status = "“\(o.name)” will be the harmony of the motif (\(o.keyLabel)). Next: write the motif."
        refreshCurrentEntry()
    }

    func discardProgression(_ o: ProgOption) {
        guard !busy else { return }
        if playingURL == o.url { stop() }
        discarded.insert(o.url.path)
        progressionOptions.removeAll { $0.id == o.id }
        if selectedProgID == o.id { selectedProgID = nil }
        history = history.map { e in
            var e = e
            e.snapshot.progressions.removeAll { $0.url == o.url }
            if e.snapshot.selectedProgID == o.id { e.snapshot.selectedProgID = nil }
            return e
        }
        dropEmptySteps()
        status = "Progression \(o.index) discarded and its file deleted."
        saveHistory()
        send(["cmd": "delete_files", "paths": [o.url.path]])
    }

    // MARK: Saved with the session

    func progressionJSON(_ o: ProgOption) -> [String: Any] {
        ["path": o.url.path, "index": o.index, "name": o.name, "why": o.why, "progression": o.progression, "tonic": o.tonic,
         "keyMode": o.keyMode, "keyLabel": o.keyLabel,
         "bars": o.bars.map { bar in bar.map { ["symbol": $0.symbol, "roman": $0.roman, "notes": $0.notes, "outside": $0.outside] as [String: Any] } }]
    }

    func progression(from j: [String: Any]) -> ProgOption? {
        guard let path = j["path"] as? String, !discarded.contains(path), FileManager.default.fileExists(atPath: path) else { return nil }
        let bars = (j["bars"] as? [[[String: Any]]] ?? []).map { bar in
            bar.map { ProgChord(symbol: $0["symbol"] as? String ?? "", roman: $0["roman"] as? String ?? "",
                                notes: $0["notes"] as? String ?? "", outside: $0["outside"] as? [String] ?? []) }
        }
        return ProgOption(index: j["index"] as? Int ?? 1, url: URL(fileURLWithPath: path), name: j["name"] as? String ?? "",
                          why: j["why"] as? String ?? "", progression: j["progression"] as? String ?? "",
                          tonic: j["tonic"] as? Int ?? 0, keyMode: j["keyMode"] as? String ?? "major",
                          keyLabel: j["keyLabel"] as? String ?? "", bars: bars)
    }

    // MARK: Step 3: the chords of the bars being added

    /// The progression from step 1 carried on from where the melody ends: the chords for the bars about to be added. Empty when no
    /// progression was chosen (then the app picks chords as before).
    var continuedChords: String {
        let start = chordBars.isEmpty ? Int(bars) : chordBars.count
        return Self.continuation(of: motifProgression, from: start, count: Int(expandBars))
    }

    /// The chords sent with Expand: the ones the user wrote or chose when modifying, else the original progression carried on.
    var effectiveExpandProgression: String {
        modifyExpandChords ? expandProgression.trimmingCharacters(in: .whitespacesAndNewlines) : continuedChords
    }

    func startModifyingChords() {
        modifyExpandChords = true
        if expandProgression.trimmingCharacters(in: .whitespaces).isEmpty { expandProgression = continuedChords }
    }

    func useOriginalChords() {
        modifyExpandChords = false
        expandProgression = ""
        expandModes = ""
        extendChordOptions = []
    }

    /// Ask the language model for the next bars' chords, continuing the ones the melody has. Typed chords are used as written.
    func proposeExtendChords() {
        guard ready, !busy, let c = selected else { return }
        stop()
        extendChordOptions = []
        busy = true
        let typed = expandChordPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        status = "Proposing chords for the next \(Int(expandBars)) bars…"
        send(["cmd": "progressions", "source_midi": c.url.path, "scope": "extend", "prompt": typed, "text": typed,
              "bars": Int(expandBars), "sig": c.sig, "bpm": c.tempo, "mode": "auto", "llm": llm, "count": 3,
              "session_name": sessionName])
    }

    func useExtendChords(_ o: ProgOption) {
        expandProgression = o.progression
        status = "The new bars will follow “\(o.name)”: \(o.progression)"
    }

    /// 'Dm7 G7 | Cmaj7' read as bars, then `count` bars from bar `start` on, repeating from the top when the progression runs out.
    static func continuation(of text: String, from start: Int, count: Int) -> String {
        let groups = text.contains("|") ? text.split(separator: "|").map(String.init) : text.replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
        var bars: [String] = [], previous = ""
        for g in groups {
            let chords = g.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init).map { w -> String in
                if w == "%" { return previous }
                previous = w
                return w
            }
            if !chords.isEmpty { bars.append(chords.joined(separator: " ")) }
        }
        guard !bars.isEmpty, count > 0 else { return "" }
        return (0..<count).map { bars[(start + $0) % bars.count] }.joined(separator: " | ")
    }
}
