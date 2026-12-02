import AVFoundation

/// Plays a MIDI file through the sound bank, out of the speaker chosen in Settings, Audio. (AVMIDIPlayer can only use the
/// system's default output, so this runs the same synth in an engine of its own.)
final class MidiPlayer {
    private let engine = AVAudioEngine()
    private let sequencer: AVAudioSequencer
    private let length: Double
    private var finish: DispatchSourceTimer?

    init(contentsOf url: URL, soundBankURL: URL) throws {
        let synth = try MixRender.attachSynth(to: engine, midi: url, bank: soundBankURL)
        engine.connect(synth, to: engine.mainMixerNode, format: nil)
        let seq = AVAudioSequencer(audioEngine: engine)
        try seq.load(from: url, options: [])
        var seconds = 0.0
        for track in seq.tracks { track.destinationAudioUnit = synth; seconds = max(seconds, track.lengthInSeconds) }
        sequencer = seq
        length = seconds
        AudioDevices.shared.route(engine)
    }

    func prepareToPlay() {
        engine.prepare()
        sequencer.prepareToPlay()
    }

    var currentPosition: TimeInterval {
        get { sequencer.currentPositionInSeconds }
        set { sequencer.currentPositionInSeconds = newValue }
    }

    /// Starts playing; `completion` runs once, when the last note is over (not when stopped by `stop()`).
    func play(_ completion: @escaping () -> Void) {
        do {
            try engine.start()
            try sequencer.start()
        } catch { completion(); return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in
            guard let self, self.sequencer.currentPositionInSeconds >= self.length + 1 else { return }
            self.stop()
            completion()
        }
        finish = timer
        timer.resume()
    }

    func stop() {
        finish?.cancel()
        finish = nil
        if sequencer.isPlaying { sequencer.stop() }
        engine.stop()
    }
}
