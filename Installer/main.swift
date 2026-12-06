import AppKit
import Darwin

private struct InstallError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor
private func install() async throws {
    let fm = FileManager.default
    let lockURL = fm.temporaryDirectory.appendingPathComponent("jp.orbitdesk.installer.lock")
    let lock = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
    guard lock >= 0 else { throw POSIXError(.EACCES) }
    defer { close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        throw InstallError("すでに別のインストーラが開いています。")
    }

    let identifier = "jp.orbitdesk.mac"
    let source = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/OrbitDesk.app")
    guard let payload = Bundle(url: source), payload.bundleIdentifier == identifier,
          let version = payload.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
          let executable = payload.executableURL, fm.isExecutableFile(atPath: executable.path) else {
        throw InstallError("インストール用のOrbitDeskが見つかりません。dmgを開き直してください。")
    }

    let system = fm.urls(for: .applicationDirectory, in: .localDomainMask)[0]
    let user = fm.urls(for: .applicationDirectory, in: .userDomainMask)[0]
    var installed: [URL] = []
    for folder in [system, user] where fm.fileExists(atPath: folder.path) {
        let entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles])
        for url in entries where url.pathExtension.lowercased() == "app" {
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  Bundle(url: url)?.bundleIdentifier == identifier else { continue }
            installed.append(url)
        }
    }
    let folder = installed.first?.deletingLastPathComponent() ?? (fm.isWritableFile(atPath: system.path) ? system : user)
    let target = folder.appendingPathComponent("OrbitDesk.app", isDirectory: true)
    if fm.fileExists(atPath: target.path), !installed.contains(target) {
        throw InstallError("\(target.path) に別の項目があります。移動してから再試行してください。")
    }

    NSApp.activate(ignoringOtherApps: true)
    if installed.isEmpty {
        let alert = NSAlert()
        alert.messageText = "OrbitDesk \(version) をインストールしますか？"
        alert.informativeText = "インストール先：\(target.path)"
        alert.addButton(withTitle: "インストール")
        alert.addButton(withTitle: "いいえ").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
    } else {
        // Collect consent for each copy before quitting an app or moving any file.
        for (index, url) in installed.enumerated() {
            let current = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            let alert = NSAlert()
            if current == version {
                alert.messageText = "インストール済みの OrbitDesk \(version) を削除して、同じバージョンを再インストールしますか？"
            } else {
                let previous = current ?? "（バージョン不明）"
                alert.messageText = "OrbitDesk \(previous) を削除して \(version) に入れ替えますか？"
            }
            let progress = installed.count > 1 ? "削除の確認（\(index + 1)/\(installed.count)件）\n" : ""
            alert.informativeText = "\(progress)削除対象：\(url.path)\nアプリ本体をゴミ箱に移します。表示設定は引き継がれます。"
            alert.addButton(withTitle: "はい、削除して入れ替える").keyEquivalent = ""
            alert.addButton(withTitle: "いいえ、残す").keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
    }

    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let staging = folder.appendingPathComponent(".OrbitDesk-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: staging) }
    let staged = staging.appendingPathComponent("OrbitDesk.app", isDirectory: true)
    try fm.copyItem(at: source, to: staged)

    let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
    guard running.allSatisfy({ app in installed.contains { $0.path == app.bundleURL?.path } }) else {
        throw InstallError("別の場所から起動中のOrbitDeskを終了して、もう一度お試しください。")
    }
    let reopen = running.first?.bundleURL
    var removed: [(original: URL, trash: URL)] = []
    var placed = false
    do {
        for app in running { _ = app.terminate() }
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while running.contains(where: { !$0.isTerminated }) {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw InstallError("起動中のOrbitDeskを終了してから再試行してください。")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        for old in installed {
            var trash: NSURL?
            try fm.trashItem(at: old, resultingItemURL: &trash)
            if let trash { removed.append((old, trash as URL)) }
        }
        try fm.moveItem(at: staged, to: target)
        placed = true
        _ = try await NSWorkspace.shared.openApplication(at: target, configuration: .init())
    } catch {
        if placed { try fm.moveItem(at: target, to: staged) }
        for backup in removed.reversed() { try fm.moveItem(at: backup.trash, to: backup.original) }
        if let reopen, running.allSatisfy(\.isTerminated) {
            _ = try? await NSWorkspace.shared.openApplication(at: reopen, configuration: .init())
        }
        throw error
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    do { try await install() }
    catch {
        let alert = NSAlert(error: error)
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    NSApp.terminate(nil)
}
app.run()
