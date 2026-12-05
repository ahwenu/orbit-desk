import AppKit
import Darwin

private struct DesktopIconError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// All preference changes belong to a single short-lived helper. Its input reaches EOF
/// even if the UI process crashes. The file lock serializes quit/reopen transitions.
@MainActor
final class DesktopIcons {
    private static let helperArgument = "--manage-desktop-icons"
    private var lifetime: FileHandle?
    private var worker: Process?

    func hide(completion: @escaping (Result<Void, Error>) -> Void) {
        guard worker == nil else { return }
        guard let executable = Bundle.main.executableURL else {
            completion(.failure(DesktopIconError("OrbitDesk の実行ファイルが見つかりません。")))
            return
        }
        let input = Pipe()
        let status = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = [Self.helperArgument]
        process.standardInput = input
        process.standardOutput = status
        do {
            try process.run()
            lifetime = input.fileHandleForWriting
            worker = process
        } catch {
            completion(.failure(error))
            return
        }
        let reader = status.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let data = reader.readDataToEndOfFile()
            try? reader.close()
            let message = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self, self.worker === process else { return }
                if message == "OK" {
                    completion(.success(()))
                } else {
                    self.restore()
                    completion(.failure(DesktopIconError(message.isEmpty ? "デスクトップの表示を切り替えられませんでした。" : message)))
                }
            }
        }
    }

    func restore() {
        try? lifetime?.close()
        lifetime = nil
        worker = nil
    }

    static func runRecoveryHelperIfRequested() -> Bool {
        guard CommandLine.arguments.dropFirst().first == helperArgument else { return false }
        signal(SIGPIPE, SIG_IGN)
        func report(_ message: String) {
            try? FileHandle.standardOutput.write(contentsOf: Data(message.utf8))
            try? FileHandle.standardOutput.close()
        }
        do {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            ).appendingPathComponent("OrbitDesk", isDirectory: true)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let lock = open(support.appendingPathComponent("DesktopIcons.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard lock >= 0 else { throw POSIXError(.EACCES) }
            defer { close(lock) }
            // A prior helper may still be restoring Finder after a quick relaunch.
            let deadline = ProcessInfo.processInfo.systemUptime + 14
            while flock(lock, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw DesktopIconError("ほかの OrbitDesk がデスクトップの表示を管理しています。")
                }
                Thread.sleep(forTimeInterval: 0.08)
            }
            let transaction = FinderDesktopTransaction(journal: support.appendingPathComponent("DesktopIcons.plist"))
            do {
                try transaction.hide()
            } catch {
                // If the Finder was busy, it never reloaded the changed preference.
                do { try transaction.restore() } catch { NSLog("OrbitDesk restore: %@", error.localizedDescription) }
                throw error
            }
            report("OK")
            _ = FileHandle.standardInput.readDataToEndOfFile()
            do {
                try transaction.restore()
            } catch {
                // The durable journal is retained for the next launch.
                NSLog("OrbitDesk restore: %@", error.localizedDescription)
            }
        } catch {
            report(error.localizedDescription)
        }
        return true
    }
}

private final class FinderDesktopTransaction {
    private let journal: URL
    private let domain = "com.apple.finder" as CFString
    private let key = "CreateDesktop" as CFString
    private var attemptedReload = false

    init(journal: URL) { self.journal = journal }

    private func readPreference() -> Any? {
        _ = CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private func writePreference(_ value: Any?) throws {
        CFPreferencesSetValue(key, value as CFPropertyList?, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw DesktopIconError("Finder のデスクトップ設定を保存できませんでした。")
        }
    }

    private var finder: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
    }

    private func readJournal() throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: journal.path) else { return nil }
        guard let state = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: journal), format: nil
        ) as? [String: Any], state["finderPID"] is NSNumber else {
            throw DesktopIconError("Finder の復元情報を読み取れませんでした。")
        }
        return state
    }

    func hide() throws {
        let current = readPreference()
        if let state = try readJournal() {
            if (current as? NSNumber)?.boolValue == false {
                // The helper and UI both stopped before cleanup. Adopt the existing
                // snapshot so the original value survives a reboot or a second crash.
                if let pid = state["finderPID"] as? Int32, pid == finder?.processIdentifier {
                    try reloadFinder()
                }
                return
            }
            try FileManager.default.removeItem(at: journal)
        }
        guard (current as? NSNumber)?.boolValue != false else { return }
        var state: [String: Any] = ["finderPID": Int(finder?.processIdentifier ?? 0)]
        state["original"] = current
        let data = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
        try data.write(to: journal, options: .atomic)
        try writePreference(false)
        try reloadFinder()
    }

    func restore() throws {
        guard let state = try readJournal() else { return }
        if (readPreference() as? NSNumber)?.boolValue == false {
            try writePreference(state["original"])
            let originalPID = (state["finderPID"] as? NSNumber)?.int32Value
            // A declined Quit leaves the original Finder running, with its original
            // desktop already visible. In that case no second Quit is necessary.
            if !attemptedReload || finder?.processIdentifier != originalPID {
                try reloadFinder()
            }
        }
        try FileManager.default.removeItem(at: journal)
    }

    private func reloadFinder() throws {
        guard let old = finder else { return }
        attemptedReload = true
        let pid = old.processIdentifier
        guard old.terminate() || kill(pid, 0) != 0 else {
            throw DesktopIconError("Finder が再起動の要求を受け付けませんでした。Finder の作業が終わってから再試行してください。")
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 9
        while kill(pid, 0) == 0 {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw DesktopIconError("Finder は作業中のため、表示の切り替えを保留しました。作業が終わってから再試行してください。")
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        if let current = finder, current.processIdentifier != pid { return }
        // Graceful Quit may leave Finder stopped. Launch it in the background.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        var reply: Result<NSRunningApplication, Error>?
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
            DispatchQueue.main.async {
                if let app { reply = .success(app) }
                else { reply = .failure(error ?? DesktopIconError("Finder を再度開けませんでした。")) }
            }
        }
        let launchDeadline = ProcessInfo.processInfo.systemUptime + 6
        while reply == nil, ProcessInfo.processInfo.systemUptime < launchDeadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        if case .failure(let error) = reply { throw error }
        guard reply != nil || finder != nil else { throw DesktopIconError("Finder の起動を確認できませんでした。") }
    }
}
