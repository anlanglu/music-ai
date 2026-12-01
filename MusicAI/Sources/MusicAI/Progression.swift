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
}
