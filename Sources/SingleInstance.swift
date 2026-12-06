import AppKit
import Darwin
import Security

private struct AppVersion: Comparable {
    let release: String
    let build: String

    init?(_ bundle: Bundle?) {
        guard let release = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = bundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return nil }
        self.release = release
        self.build = build
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        let order = lhs.release.compare(rhs.release, options: .numeric)
        return (order == .orderedSame ? lhs.build.compare(rhs.build, options: .numeric) : order) == .orderedAscending
    }
}

private struct LaunchError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor
enum SingleInstance {
    /// A non-nil handle grants ownership of the UI until process exit. Darwin
    /// releases the record lock on exit or crash; the recovery helper never owns it.
    static func acquire() async throws -> FileHandle? {
        guard let identifier = Bundle.main.bundleIdentifier, let version = AppVersion(.main) else {
            throw LaunchError("アプリのバージョン情報を読み取れませんでした。")
        }
        var ownCode: SecCode?
        var ownStaticCode: SecStaticCode?
        var requirement: SecRequirement?
        if SecCodeCopySelf([], &ownCode) == errSecSuccess, let ownCode,
           SecCodeCopyStaticCode(ownCode, [], &ownStaticCode) == errSecSuccess, let ownStaticCode {
            SecCodeCopyDesignatedRequirement(ownStaticCode, [], &requirement)
        }

        if let newest = newerInstallation(than: version, identifier: identifier, requirement: requirement) {
            if !peers(identifier).contains(where: { $0.bundleURL?.standardizedFileURL == newest.standardizedFileURL }) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                // Launch this particular bundle even though we have the same identifier.
                config.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(at: newest, configuration: config)
            }
            return nil
        }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(identifier + ".ui.lock")
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var lock = flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        var requested = Set<pid_t>()
        let deadline = ProcessInfo.processInfo.systemUptime + 15

        func waitForQuit() async throws {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw LaunchError("起動中のOrbitDeskの終了を待っています。そのアプリを終了してから、最新版を開いてください。")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        func requestQuit(_ app: NSRunningApplication) async throws {
            guard !app.isTerminated, requested.insert(app.processIdentifier).inserted else { return }
            var guest: SecCode?
            let attributes = [kSecGuestAttributePid as String: NSNumber(value: app.processIdentifier)] as CFDictionary
            guard let requirement, SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess,
                  let guest, SecCodeCheckValidity(guest, [], requirement) == errSecSuccess else {
                // Launch Services can still list a process which has just exited.
                try await Task.sleep(nanoseconds: 150_000_000)
                if app.isTerminated || (kill(app.processIdentifier, 0) == -1 && errno == ESRCH) { return }
                throw LaunchError("起動中のOrbitDeskの署名を確認できませんでした。手動で終了してから、最新版を開いてください。")
            }
            _ = app.terminate()
        }

        while fcntl(fd, F_SETLK, &lock) == -1 {
            guard errno == EAGAIN || errno == EACCES else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            var owner = lock
            guard fcntl(fd, F_GETLK, &owner) != -1 else { throw POSIXError(.EIO) }
            if owner.l_type != Int16(F_UNLCK),
               let app = peers(identifier).first(where: { $0.processIdentifier == owner.l_pid }),
               let other = app.bundleURL.flatMap(Bundle.init(url:)).flatMap(AppVersion.init) {
                guard other < version else { return nil }
                try await requestQuit(app)
            }
            try await waitForQuit()
        }

        // Releases predating the lock can already be on screen. Finish their
        // normal shutdown (including Finder restoration) before creating our UI.
        let others = peers(identifier)
        var retiring: [NSRunningApplication] = []
        for app in others where !app.isTerminated {
            let bundle = app.bundleURL.flatMap(Bundle.init(url:))
            guard let other = AppVersion(bundle),
                  !(version < other) else { return nil }
            // Other participants cannot own the UI while we hold the lock.
            // Let waiting contenders elect themselves without termination requests.
            if other < version && bundle?.object(forInfoDictionaryKey: "OrbitDeskUsesUILock") as? Bool != true {
                try await requestQuit(app)
                retiring.append(app)
            }
        }
        while retiring.contains(where: { !$0.isTerminated }) { try await waitForQuit() }
        return handle
    }

    private static func peers(_ identifier: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
            $0.processIdentifier != getpid() && !$0.isTerminated
        }
    }

    private static func newerInstallation(than current: AppVersion, identifier: String, requirement: SecRequirement?) -> URL? {
        guard let requirement else { return nil }
        let fm = FileManager.default
        var highest = current
        var newest: URL?
        for directory in fm.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask]) {
            let entries = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
            for url in entries where url.pathExtension.lowercased() == "app" {
                guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                      let bundle = Bundle(url: url), bundle.bundleIdentifier == identifier,
                      let version = AppVersion(bundle), highest < version else { continue }
                var code: SecStaticCode?
                guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                      SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else { continue }
                highest = version
                newest = url
            }
        }
        return newest
    }
}
