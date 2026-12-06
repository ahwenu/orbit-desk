import AppKit
import Security

@MainActor
private final class LaunchObserver: NSObject, NSApplicationDelegate {
    private let identifier = "jp.orbitdesk.mac"
    private var observation: NSKeyValueObservation?
    private var seen = Set<pid_t>()
    private var handoff: Task<Void, Never>?

    // Bind both sides of the handoff to this signed helper's own Developer ID team.
    private lazy var requirement: SecRequirement? = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String else { return nil }
        let rule = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        var result: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &result) == errSecSuccess else { return nil }
        return result
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // runningApplications includes menu-bar apps. Subscribe before taking the
        // first snapshot so launches during login or helper registration are covered.
        observation = NSWorkspace.shared.observe(\.runningApplications, options: [.initial]) { [weak self] _, _ in
            Task { @MainActor in self?.applicationsChanged() }
        }
    }

    private func applicationsChanged() {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { !$0.isTerminated }
        let previous = seen
        seen = Set(apps.map(\.processIdentifier))
        for app in apps where !previous.contains(app.processIdentifier) {
            guard let url = app.bundleURL, let bundle = Bundle(url: url),
                  bundle.object(forInfoDictionaryKey: "OrbitDeskUsesUILock") as? Bool != true,
                  let version = AppVersion(bundle), let requirement, trusted(app, requirement),
                  let newest = InstalledReleases.newerInstallation(than: version, identifier: identifier, requirement: requirement),
                  Bundle(url: newest)?.object(forInfoDictionaryKey: "OrbitDeskUsesUILock") as? Bool == true else { continue }
            if apps.contains(where: { $0.bundleURL?.standardizedFileURL == newest.standardizedFileURL && trusted($0, requirement) }) {
                _ = app.terminate()
            } else if handoff == nil {
                handoff = Task {
                    defer { handoff = nil }
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = false
                    config.createsNewApplicationInstance = true
                    do {
                        // The new app's startup lock and normal quit protocol handle
                        // the legacy process before the new desktop UI is created.
                        _ = try await NSWorkspace.shared.openApplication(at: newest, configuration: config)
                    } catch {
                        NSLog("OrbitDesk: could not open %@: %@", newest.path, error.localizedDescription)
                    }
                }
            }
        }
    }

    private func trusted(_ app: NSRunningApplication, _ requirement: SecRequirement) -> Bool {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: app.processIdentifier)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let observer = LaunchObserver()
    app.delegate = observer
    withExtendedLifetime(observer) { app.run() }
}
