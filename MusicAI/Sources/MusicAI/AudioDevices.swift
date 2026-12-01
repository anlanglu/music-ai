import AVFoundation
import AudioToolbox
import CoreAudio
import SwiftUI

/// The sound cards, speakers and microphones this Mac has, and which of them Composer uses. An empty choice means the
/// system's own default (whatever is picked in System Settings, Sound), which also stands in when a chosen device is unplugged.
final class AudioDevices: ObservableObject {
    static let shared = AudioDevices()

    struct Device: Identifiable, Hashable {
        let id: AudioDeviceID
        let uid: String
        let name: String
    }

    @Published private(set) var outputs: [Device] = []
    @Published private(set) var inputs: [Device] = []
    @Published var outputUID: String { didSet { UserDefaults.standard.set(outputUID, forKey: "outputDeviceUID") } }
    @Published var inputUID: String { didSet { UserDefaults.standard.set(inputUID, forKey: "inputDeviceUID") } }
    private var listening = false

    private init() {
        outputUID = UserDefaults.standard.string(forKey: "outputDeviceUID") ?? ""
        inputUID = UserDefaults.standard.string(forKey: "inputDeviceUID") ?? ""
        refresh()
        watch()
    }

    /// The chosen device if it is still connected, else nil (the system default).
    func output() -> Device? { outputs.first { $0.uid == outputUID } }
    func input() -> Device? { inputs.first { $0.uid == inputUID } }

    func refresh() {
        let all = Self.all()
        outputs = all.filter { Self.channels($0.id, input: false) > 0 }
        inputs = all.filter { Self.channels($0.id, input: true) > 0 }
    }

    /// Re-reads the lists when something is plugged in or removed.
    private func watch() {
        guard !listening else { return }
        listening = true
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main) { [weak self] _, _ in
            self?.refresh()
        }
    }

    private static func all() -> [Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            return Device(id: id, uid: uid, name: name)
        }
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// How many channels the device has on its input or output side (0: it is not that kind of device).
    private static func channels(_ id: AudioDeviceID, input: Bool) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Points an engine's output (the speaker) at the chosen device.
    func route(_ engine: AVAudioEngine) {
        guard var id = output()?.id, let unit = engine.outputNode.audioUnit else { return }
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id,
                             UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    /// Points an engine's input (the microphone) at the chosen device. Do this before asking for the input format.
    func routeInput(_ engine: AVAudioEngine) {
        guard var id = input()?.id, let unit = engine.inputNode.audioUnit else { return }
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id,
                             UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    /// Sends a file player to the chosen speaker.
    func route(_ player: AVAudioPlayer) { player.currentDevice = output()?.uid }
}

/// Listens to the chosen microphone and hands out its sound, one buffer at a time (on an audio thread).
final class MicCapture {
    private var engine: AVAudioEngine?
    private(set) var sampleRate = 44100.0

    var running: Bool { engine != nil }

    /// Starts listening; `onBuffer` gets the first channel of each stretch of sound. Throws if the device would not open.
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        stop()
        let engine = AVAudioEngine()
        AudioDevices.shared.routeInput(engine)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "Composer", code: 1, userInfo: [NSLocalizedDescriptionKey: "That microphone has no sound coming in."])
        }
        sampleRate = format.sampleRate
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in onBuffer(buffer) }
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    /// How loud a buffer is, 0...1 (its first channel).
    static func level(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[0][i] * data[0][i] }
        let db = 20 * log10(max(sqrt(sum / Float(buffer.frameLength)), 1e-6))
        return Double(max(0, min(1, (db + 50) / 50)))
    }
}

/// Writes the first channel of what a microphone hears into a mono 16-bit WAV file.
final class WavWriter {
    let url: URL
    private let file: AVAudioFile
    private let format: AVAudioFormat

    init(url: URL, sampleRate: Double) throws {
        self.url = url
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
                                                           AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                                           AVLinearPCMIsFloatKey: false])
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        guard let src = buffer.floatChannelData,
              let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength) else { return }
        mono.frameLength = buffer.frameLength
        mono.floatChannelData![0].update(from: src[0], count: Int(buffer.frameLength))
        try? file.write(from: mono)
    }
}

/// Settings, Audio: which speaker and microphone Composer uses, and a microphone test.
final class MicTest: ObservableObject {
    @Published var listening = false
    @Published var level = 0.0
    @Published var peak = 0.0           // the loudest it has been since the test began
    @Published var message = ""
    @Published var recording = false
    @Published var playing = false
    private let capture = MicCapture()
    private var writer: WavWriter?
    private var take: URL?
    private var player: AVAudioPlayer?

    func toggleListening() { listening ? stop() : listen() }

    /// Starts the meter (asking for microphone access the first time).
    func listen() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: begin()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { if ok { self.begin() } else { self.message = Self.denied } }
            }
        default: message = Self.denied
        }
    }

    static let denied = "Composer can't use the microphone. Turn it on for Composer in System Settings, Privacy & Security, Microphone."

    private func begin() {
        stopPlayback()
        message = ""
        peak = 0
        do {
            try capture.start { [weak self] buffer in
                let level = MicCapture.level(buffer)
                self?.writer?.write(buffer)
                DispatchQueue.main.async {
                    guard let self, self.listening else { return }
                    self.level = level
                    self.peak = max(self.peak, level)
                }
            }
            listening = true
        } catch { message = "Couldn't open that microphone: \(error.localizedDescription)" }
    }

    func stop() {
        capture.stop()
        writer = nil
        listening = false
        recording = false
        level = 0
        stopPlayback()
    }

    /// Records three seconds from the meter's microphone, then plays them back through the chosen speaker.
    func recordAndPlay() {
        if !listening { listen() }
        guard AVCaptureDevice.authorizationStatus(for: .audio) != .denied else { message = Self.denied; return }
        stopPlayback()
        // the meter may still be starting (the first time, while the permission question is up)
        DispatchQueue.main.asyncAfter(deadline: .now() + (listening ? 0 : 0.6)) { [weak self] in self?.recordNow() }
    }

    private func recordNow() {
        guard listening else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("composer-mic-test-\(UUID().uuidString).wav")
        guard let w = try? WavWriter(url: url, sampleRate: capture.sampleRate) else { message = "Couldn't record a test."; return }
        take = url
        writer = w
        recording = true
        message = "Say something…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.recording else { return }
            self.writer = nil
            self.recording = false
            self.message = ""
            self.playTake()
        }
    }

    private func playTake() {
        guard let url = take, let p = try? AVAudioPlayer(contentsOf: url) else { message = "Couldn't play the test back."; return }
        AudioDevices.shared.route(p)
        player = p
        p.play()
        playing = true
        message = peak < 0.05 ? "That was very quiet or silent. Check the microphone choice and its volume." : ""
        DispatchQueue.main.asyncAfter(deadline: .now() + p.duration + 0.2) { [weak self] in
            if self?.player === p { self?.playing = false }
        }
    }

    func stopPlayback() { player?.stop(); playing = false }

    /// Switching microphone restarts the meter on the new one.
    func deviceChanged() { if listening { capture.stop(); listening = false; begin() } }
}

struct AudioSettingsView: View {
    @ObservedObject var devices = AudioDevices.shared
    @StateObject private var test = MicTest()

    var body: some View {
        Form {
            Section("Speaker") {
                Picker("Play sound through", selection: $devices.outputUID) {
                    Text("System default").tag("")
                    ForEach(devices.outputs) { Text($0.name).tag($0.uid) }
                    if !devices.outputUID.isEmpty, devices.output() == nil { Text("Chosen speaker (not connected)").tag(devices.outputUID) }
                }
                Text("Used for playing melodies and sung versions. A change applies to the next Play.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Microphone") {
                Picker("Record voice from", selection: $devices.inputUID) {
                    Text("System default").tag("")
                    ForEach(devices.inputs) { Text($0.name).tag($0.uid) }
                    if !devices.inputUID.isEmpty, devices.input() == nil { Text("Chosen microphone (not connected)").tag(devices.inputUID) }
                }
                .onChange(of: devices.inputUID) { _, _ in test.deviceChanged() }
                HStack {
                    Button(test.listening ? "Stop test" : "Test microphone") { test.toggleListening() }
                    Button("Record 3 seconds and play back") { test.recordAndPlay() }
                        .disabled(test.recording || test.playing)
                    if test.recording { Image(systemName: "circle.fill").foregroundStyle(.red) }
                    if test.playing { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary) }
                }
                ProgressView(value: test.level).opacity(test.listening ? 1 : 0.3)
                Text(test.listening ? "Speak or sing: the bar should move. A good level reaches about halfway or more."
                                    : "Press Test microphone and speak: the bar shows what Composer hears.")
                    .font(.caption).foregroundStyle(.secondary)
                if !test.message.isEmpty {
                    HStack {
                        Text(test.message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        if test.message.hasPrefix("Composer can't") { Button("Open Settings") { VoiceRecorder.openMicrophoneSettings() } }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding(.vertical, 8)
        .onDisappear { test.stop() }
    }
}
