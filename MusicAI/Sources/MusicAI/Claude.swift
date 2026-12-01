import AVFoundation
import SwiftUI

/// Records the user singing into a temporary WAV file (one take, at most 30 seconds: that is all the voice maker uses).
final class VoiceRecorder: NSObject, ObservableObject {
    static let limit = 30.0
    @Published var recording = false
    @Published var seconds = 0.0
    @Published var level = 0.0          // 0...1, how loud the singing is right now
    @Published var message = ""
    @Published var playing = false
    @Published var take: URL?
    private let capture = MicCapture()
    private var writer: WavWriter?
    private var player: AVAudioPlayer?
    private var started = Date()
    private var timer: Timer?

    func toggle() { recording ? stop() : start() }

    private func start() {
        stopPlayback()
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: begin()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { if ok { self.begin() } else { self.denied() } }
            }
        default: denied()
        }
    }

    private func denied() { message = MicTest.denied }

    static func openMicrophoneSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(u) }
    }

    private func begin() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("composer-voice-\(UUID().uuidString).wav")
        do {
            // the first buffer opens the file at the microphone's own rate (every take is mono 16-bit WAV)
            var w: WavWriter?
            let lock = NSLock()
            try capture.start { [weak self] buffer in
                lock.lock()
                if w == nil { w = try? WavWriter(url: url, sampleRate: buffer.format.sampleRate); self?.writer = w }
                w?.write(buffer)
                lock.unlock()
                let level = MicCapture.level(buffer)
                DispatchQueue.main.async { self?.level = level }
            }
            take = nil
            seconds = 0
            message = ""
            recording = true
            started = Date()
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.seconds = Date().timeIntervalSince(self.started)
                if self.seconds >= Self.limit { self.stop() }
            }
        } catch { message = "Couldn't record: \(error.localizedDescription)" }
    }

    func stop() {
        guard recording else { return }
        capture.stop()
        timer?.invalidate()
        recording = false
        level = 0
        take = writer?.url
        writer = nil
        message = take == nil ? "Nothing was recorded. Check the microphone in Composer, Settings, Audio." :
            (seconds < 8 ? "That is short. 10 to 30 seconds of singing with words works best." : "")
    }

    func togglePlayback() {
        if playing { stopPlayback(); return }
        guard let url = take, let p = try? AVAudioPlayer(contentsOf: url) else { return }
        AudioDevices.shared.route(p)
        player = p
        p.play()
        playing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + p.duration + 0.2) { [weak self] in
            if self?.player === p { self?.playing = false }
        }
    }

    func stopPlayback() { player?.stop(); playing = false }
    func finish() { if recording { stop() }; stopPlayback() }
}

final class VoiceForm: ObservableObject {
    @Published var file: URL?
    @Published var recorded = false
    @Published var name = ""
    @Published var language = "English"
    @Published var permission = false
}


/// How many bars each lyric line takes. Shared by the Lyrics sheet and the singing controls.
struct LineBarsPicker: View {
    @ObservedObject var vm: ViewModel

    var body: some View {
        Picker("Each lyric line takes", selection: $vm.lineBars) {
            Text("Automatic").tag(0)
            ForEach(1...4, id: \.self) { Text($0 == 1 ? "1 bar" : "\($0) bars").tag($0) }
        }
        .help("How many bars one line of lyrics is sung over. Automatic uses about four syllables a bar, so one extra syllable can change a line's length. A number fixes it for every line: the words are spread over those bars. Write [2] after a line to give just that line its own length.")
        .onChange(of: vm.lineBars) { _, _ in vm.scheduleLyricsCheck() }
    }
}

/// The lyrics, kept apart from the melody. Nothing is composed here: with the Voice instrument, the Motif and Extend steps
/// take as many lines as fit the bars asked for and carry on with the next line each time.
struct LyricsSheet: View {
    @ObservedObject var vm: ViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Lyrics").font(.title3).bold()
            Text("Put in as many lines as you like, one line of text per musical phrase; a blank line ends a verse (a sung section stops at the end of a verse when it can). Write [2] after a line to give it 2 bars (1 to 4). They are only kept here. Choose the Voice instrument in the Motif step and the melody takes as many lines as fit the bars you ask for; each extension of that melody carries on with the next line, and it never has to use them all.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $vm.lyrics)
                .font(.body)
                .frame(minHeight: 180)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                .onChange(of: vm.lyrics) { _, _ in vm.scheduleLyricsCheck() }
                .onAppear { vm.scheduleLyricsCheck() }
            LineBarsPicker(vm: vm)
            ScrollView {
                Text(vm.lyricsInfo.isEmpty ? " " : vm.lyricsInfo).font(.system(.caption, design: .monospaced))
                    .foregroundStyle(vm.lyricsInfo.isEmpty || vm.lyricsOK ? Color.secondary : Color.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(minHeight: 40, maxHeight: 130)
            Divider()
            Text("Singing (demo): a local voice model (SoulX-Singer) sings the lyric lines of the melody chosen on the right: the singing added in step 5, or a melody for the Voice instrument, each in the singers chosen for it. Parts of the melody for other instruments, and any accompaniment you added (steps 5–6), are mixed in. About 15 seconds a line.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Check lyrics") { vm.checkLyrics() }
                    .disabled(vm.busy || !vm.ready || !vm.hasLyrics)
                Button("Sing the chosen melody") { vm.singSelected() }
                    .disabled(vm.busy || !vm.ready || vm.selected == nil)
                Button(vm.vocalPlaying ? "Stop" : "Play") { vm.vocalPlaying ? vm.stopVocal() : vm.playVocal() }
                    .disabled(vm.vocalURL == nil)
                if let url = vm.vocalURL {
                    Button("Show file") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                Spacer()
                Button("Done") { vm.stopVocal(); vm.showLyrics = false }
                    .keyboardShortcut(.defaultAction)
            }
            if !vm.status.isEmpty { Text(vm.status).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
        }
        .padding(20)
        .frame(width: 540)
    }
}

/// Makes a new singer from a recording. The recording is only read here; nothing is uploaded anywhere.
struct AddVoiceSheet: View {
    @ObservedObject var vm: ViewModel
    @StateObject private var form = VoiceForm()
    @StateObject private var mic = VoiceRecorder()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a voice").font(.title3).bold()
            Text("Record yourself singing, or pick a recording of one person singing alone (no band or backing), 10 to 30 seconds, clean, with words. The model works out the words and notes in it (about a minute) and then sings in that voice. Everything stays on this Mac; the first 30 seconds are used.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Choose file…") {
                    let p = NSOpenPanel()
                    p.allowedContentTypes = [.audio]
                    p.allowsMultipleSelection = false
                    if p.runModal() == .OK, let u = p.url {
                        mic.finish()
                        form.recorded = false
                        form.file = u
                        if form.name.isEmpty { form.name = u.deletingPathExtension().lastPathComponent }
                    }
                }
                Button(mic.recording ? "Stop" : "Record…") { mic.toggle() }
                .tint(mic.recording ? .red : nil)
                .help("Sing into the microphone. Composer asks for microphone access the first time.")
                SettingsLink { Image(systemName: "mic") }
                    .help("Choose the microphone and speaker, and test the microphone")
                    .simultaneousGesture(TapGesture().onEnded { mic.finish() })
                Text(form.recorded ? "Your recording (\(Int(mic.seconds)) s)" : (form.file?.lastPathComponent ?? "No recording chosen"))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            if mic.recording {
                HStack {
                    Image(systemName: "circle.fill").foregroundStyle(.red)
                    Text(String(format: "%d:%02d / 0:30", Int(mic.seconds) / 60, Int(mic.seconds) % 60)).monospacedDigit()
                    ProgressView(value: mic.level)
                }
                Text("Sing a verse or a few phrases, with words and no backing music. It stops by itself at 30 seconds.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if form.recorded {
                HStack {
                    Button(mic.playing ? "Stop" : "Play back") { mic.togglePlayback() }
                    Text("Not happy with it? Press Record… again.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !mic.message.isEmpty {
                HStack {
                    Text(mic.message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    if mic.message.hasPrefix("Composer can't") {
                        Button("Open Settings") { VoiceRecorder.openMicrophoneSettings() }
                    }
                }
            }
            TextField("Name of the voice", text: $form.name)
            Picker("Language sung in the recording", selection: $form.language) {
                Text("English").tag("English")
                Text("Mandarin").tag("Mandarin")
            }
            Toggle("It is my own voice, or I have the singer’s permission to copy it", isOn: $form.permission)
            HStack {
                Spacer()
                Button("Cancel") { mic.finish(); vm.showAddVoice = false }
                Button("Make voice") {
                    mic.finish()
                    if let file = form.file { vm.addVoice(file, name: form.name.trimmingCharacters(in: .whitespaces), language: form.language) }
                    vm.showAddVoice = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(form.file == nil || form.name.trimmingCharacters(in: .whitespaces).isEmpty || !form.permission)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onChange(of: mic.take) { _, take in      // a take ends by the Stop button or by the 30 second limit
            guard let take else { return }
            form.file = take
            form.recorded = true
            if form.name.isEmpty { form.name = "My voice" }
        }
    }
}
