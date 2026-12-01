import AppKit
import Foundation

/// Removes Composer from this Mac: the app, what it downloaded, its settings and saved key, and (only if asked) the user's
/// sessions. Only offered in an installed copy, never in a development build run from a checkout.
enum Uninstaller {
    static var available: Bool { Backend.isBundled }

    static let supportFolder = Backend.supportFolder
    static let logsFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Composer")

    static func confirmAndRun() {
        let alert = NSAlert()
        alert.messageText = "Uninstall Composer?"
        alert.informativeText = """
            This removes:
            • Composer.app, and the Logic Pro plugin inside it
            • downloaded models, added voices and singing models (\(sizeOfSupport()))
            • Composer's settings, its saved hosted-model key and its log

            Your sessions in ~/Music/Composer are kept unless you tick the box below.
            """
        alert.alertStyle = .warning
        let box = NSButton(checkboxWithTitle: "Also delete my sessions in ~/Music/Composer", target: nil, action: nil)
        box.state = .off
        alert.accessoryView = box
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run(deleteSessions: box.state == .on)
    }

    private static func sizeOfSupport() -> String {
        guard let files = FileManager.default.enumerator(at: supportFolder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else {
            return "none"
        }
        var bytes = 0
        for case let url as URL in files { bytes += (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0 }
        return bytes == 0 ? "none" : ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    static func run(deleteSessions: Bool) {
        var failed: [String] = []
        func remove(_ url: URL) {
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            do { try FileManager.default.removeItem(at: url) } catch { failed.append(url.path) }
        }
        // the backend may be holding files in these folders
        NSApp.windows.forEach { $0.close() }
        remove(supportFolder)
        remove(logsFolder)
        if deleteSessions { remove(Backend.userFolder) }
        Keychain.set(nil, account: "hostKey")
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        // tell the system the Logic plugin is gone, then put the app in the Trash
        let appex = Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/ComposerAU.appex")
        let unregister = Process()
        unregister.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        unregister.arguments = ["-r", appex.path]
        try? unregister.run()
        unregister.waitUntilExit()
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, error in
            DispatchQueue.main.async {
                let done = NSAlert()
                if error == nil && failed.isEmpty {
                    done.messageText = "Composer was uninstalled"
                    done.informativeText = "The app is in the Trash." + (deleteSessions ? "" : " Your sessions are still in ~/Music/Composer.")
                } else {
                    done.messageText = "Composer was only partly uninstalled"
                    done.informativeText = (error == nil ? "" : "The app could not be moved to the Trash: drag Composer.app there yourself.\n")
                        + (failed.isEmpty ? "" : "These could not be removed:\n" + failed.joined(separator: "\n"))
                }
                done.runModal()
                NSApp.terminate(nil)
            }
        }
    }
}
