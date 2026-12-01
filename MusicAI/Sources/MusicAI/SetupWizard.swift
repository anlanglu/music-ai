import Foundation
import Security
import SwiftUI

/// The hosted-model key lives in the macOS Keychain, not in a file or in the defaults.
enum Keychain {
    private static let service = "Composer"

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func set(_ value: String?, account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        SecItemAdd(base.merging([kSecValueData as String: Data(value.utf8)]) { $1 } as CFDictionary, nil)
    }
}

/// What the backend says is ready on this Mac.
struct ModelState: Identifiable {
    let key: String
    let label: String
    let repo: String
    let size: String
    let downloaded: Bool
    var id: String { repo }
}

struct SetupStatus {
    var local: [ModelState] = []
    var music: [ModelState] = []
    var remoteConfigured = false
    var claudeFound = false
    var claudePath = ""
    var freeGB = 0.0

    init() {}

    init(_ d: [String: Any], freeGB: Double) {
        func models(_ k: String) -> [ModelState] {
            (d[k] as? [[String: Any]] ?? []).map {
                ModelState(key: $0["key"] as? String ?? "", label: $0["label"] as? String ?? "", repo: $0["repo"] as? String ?? "",
                           size: $0["size"] as? String ?? "", downloaded: $0["downloaded"] as? Bool ?? false)
            }
        }
        local = models("local")
        music = models("music")
        remoteConfigured = (d["remote"] as? [String: Any])?["configured"] as? Bool ?? false
        let c = d["claude"] as? [String: Any]
        claudeFound = c?["found"] as? Bool ?? false
        claudePath = c?["path"] as? String ?? ""
        self.freeGB = freeGB
    }
}

extension ViewModel {
    static let setupSeenKey = "setupSeen"
    static let hostBaseKey = "hostBase"

    /// Settings handed to the backend at launch.
    static func hostEnvironment() -> [String: String] {
        let base = UserDefaults.standard.string(forKey: hostBaseKey) ?? "", key = Keychain.get("hostKey") ?? ""
        return base.isEmpty || key.isEmpty ? [:] : ["MTPLX_BASE": base, "MTPLX_KEY": key]
    }

    func loadHostSettings() {
        hostBase = UserDefaults.standard.string(forKey: Self.hostBaseKey) ?? ""
        hostKey = Keychain.get("hostKey") ?? ""
    }

    /// The first time the app runs, show Setup.
    func showSetupIfFirstRun() {
        loadHostSettings()
        if !UserDefaults.standard.bool(forKey: Self.setupSeenKey) { openSetup() }
    }

    func openSetup() {
        loadHostSettings()
        setupStep = 0
        showSetup = true
        send(["cmd": "setup_status"])
    }

    func testHost() {
        testingHost = true
        hostMessage = ""
        send(["cmd": "setup_test", "item": "remote", "base": hostBase, "key": hostKey])
    }

    func testClaude() {
        claudeMessage = ""
        send(["cmd": "setup_test", "item": "claude"])
    }

    func download(_ m: ModelState) {
        downloadProgress[m.repo] = 0
        downloadMessage[m.repo] = nil
        send(["cmd": "setup_download", "repo": m.repo])
    }

    /// Keep the host's address and key, and tell the running backend (no restart needed). Empty fields remove them.
    func saveHost() {
        let base = hostBase.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let key = hostKey.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(base.isEmpty ? nil : base, forKey: Self.hostBaseKey)
        Keychain.set(key, account: "hostKey")
        hostBase = base
        hostKey = key
        send(["cmd": "configure", "env": ["MTPLX_BASE": base, "MTPLX_KEY": key]])
    }

    /// Setup is done: remember that, and start with a melody LLM that can actually run.
    func finishSetup() {
        saveHost()
        UserDefaults.standard.set(true, forKey: Self.setupSeenKey)
        showSetup = false
        let s = setupStatus
        if !hostBase.isEmpty && !hostKey.isEmpty { llm = "remote-27b" }
        else if s.local.first(where: { $0.key == "7B" })?.downloaded == true { llm = "7B" }
        else if let m = s.local.first(where: { $0.downloaded }) { llm = m.key }
        else if s.claudeFound { llm = "cc-sonnet-5-5" }
        status = "Setup saved. You can change it any time with the Setup button."
    }

    func skipSetup() {
        UserDefaults.standard.set(true, forKey: Self.setupSeenKey)
        showSetup = false
    }

    func handleSetup(_ ev: BackendEvent) {
        switch ev {
        case .setupStatus(let d, let free):
            setupStatus = SetupStatus(d, freeGB: free)
        case .setupResult(let item, let ok, let message, _):
            if item == "remote" { testingHost = false; hostMessage = message; hostOK = ok }
            else if item == "claude" { claudeMessage = message; claudeOK = ok }
            else {
                downloadProgress[item] = nil
                downloadMessage[item] = ok ? nil : message
                send(["cmd": "setup_status"])
            }
        case .setupProgress(let item, let done, let total):
            downloadProgress[item] = total > 0 ? min(done / total, 1) : 0
        default: break
        }
    }
}

struct SetupSheet: View {
    @ObservedObject var vm: ViewModel
    private let titles = ["This Mac", "Hosted models", "Claude", "Done"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Set up Composer").font(.title2.bold())
                Spacer()
                ForEach(0..<titles.count, id: \.self) { n in
                    Text(titles[n]).font(.caption2.bold())
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(n == vm.setupStep ? Color.accentColor : Color.gray.opacity(0.25)))
                        .foregroundStyle(n == vm.setupStep ? .white : .secondary)
                }
            }
            Text("Composer needs a language model to write melodies. Pick any of these ways, or skip a step and come back later with the Setup button.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch vm.setupStep {
                    case 0: thisMac
                    case 1: hosted
                    case 2: claude
                    default: summary
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("Skip setup") { vm.skipSetup() }.buttonStyle(.link)
                Spacer()
                if vm.setupStep > 0 { Button("Back") { vm.setupStep -= 1 } }
                if vm.setupStep < titles.count - 1 {
                    Button("Skip this step") { vm.setupStep += 1 }
                    Button("Next") { if vm.setupStep == 1 { vm.saveHost() }; vm.setupStep += 1 }.buttonStyle(.borderedProminent)
                } else {
                    Button("Finish", action: vm.finishSetup).buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 640, height: 560)
    }

    // MARK: Steps

    private var thisMac: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Models on this Mac").font(.headline)
            Text("Everything here runs offline once it is downloaded. The music model is used to extend a melody and to write accompaniment; it is small. A language model is only needed if you will not use a hosted model or Claude.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if vm.setupStatus.freeGB > 0 {
                Text(String(format: "%.0f GB free on this Mac.", vm.setupStatus.freeGB)).font(.caption).foregroundStyle(.secondary)
            }
            Text("Music model").font(.subheadline.bold())
            ForEach(vm.setupStatus.music.filter { $0.key == "small" }) { modelRow($0) }
            Text("Language model (optional)").font(.subheadline.bold()).padding(.top, 6)
            ForEach(vm.setupStatus.local) { modelRow($0) }
        }
    }

    private func modelRow(_ m: ModelState) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.label)
                Text(m.size).font(.caption).foregroundStyle(.secondary)
                if let e = vm.downloadMessage[m.repo] { Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
            if m.downloaded {
                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
            } else if let p = vm.downloadProgress[m.repo] {
                ProgressView(value: p).frame(width: 140)
                Text("\(Int(p * 100))%").font(.caption).monospacedDigit().frame(width: 36, alignment: .trailing)
            } else {
                Button("Download") { vm.download(m) }
            }
        }
        .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.1)))
    }

    private var hosted: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Models hosted on another computer").font(.headline)
            Text("If someone shares a model host with you (Qwen 9B to 125B over Tailscale), put its address and your key here. Nothing is downloaded, and it is the quickest way to start. You need to be connected to the host's Tailscale network.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Address, e.g. https://your-host.ts.net", text: $vm.hostBase).textFieldStyle(.roundedBorder)
            SecureField("Key (starts with mtr_)", text: $vm.hostKey).textFieldStyle(.roundedBorder)
            HStack {
                Button(action: vm.testHost) {
                    HStack { if vm.testingHost { ProgressView().controlSize(.small) }; Text("Test connection") }
                }
                .disabled(vm.hostBase.isEmpty || vm.hostKey.isEmpty || vm.testingHost)
                if !vm.hostMessage.isEmpty {
                    Label(vm.hostMessage, systemImage: vm.hostOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(vm.hostOK ? .green : .orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("The key is kept in your Keychain.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var claude: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Claude").font(.headline)
            Text("Composer can ask Claude to write melodies through the Claude Code tool (`claude`) on this Mac, signed in with your Claude subscription. The request goes to Anthropic and counts against your usage limits. There is no key to enter here.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Check", action: vm.testClaude)
                if !vm.claudeMessage.isEmpty {
                    Label(vm.claudeMessage, systemImage: vm.claudeOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(vm.claudeOK ? .green : .orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !vm.setupStatus.claudeFound {
                Text("To use it: install Claude Code (claude.com/claude-code), then run `claude` once in Terminal and sign in.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var summary: some View {
        let s = vm.setupStatus
        let anyLocal = s.local.contains { $0.downloaded }
        let hosted = !vm.hostBase.isEmpty && !vm.hostKey.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            Text("Ready to go").font(.headline)
            summaryRow("Music model (extend, accompaniment)", s.music.first { $0.key == "small" }?.downloaded == true)
            summaryRow("Language model on this Mac", anyLocal)
            summaryRow("Hosted models", hosted)
            summaryRow("Claude through Claude Code", s.claudeFound)
            if !(anyLocal || hosted || s.claudeFound) {
                Text("None of the ways to write melodies is set up yet. You can still look around; press Setup at the top when you are ready.")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Finish picks one that works as the starting melody model. Change it any time under Advanced → Melody LLM.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func summaryRow(_ title: String, _ ready: Bool) -> some View {
        HStack {
            Image(systemName: ready ? "checkmark.circle.fill" : "minus.circle").foregroundStyle(ready ? .green : .secondary)
            Text(title)
            Spacer()
            Text(ready ? "Ready" : "Skipped").font(.caption).foregroundStyle(.secondary)
        }
    }
}
