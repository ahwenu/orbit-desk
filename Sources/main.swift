import AppKit

MainActor.assumeIsolated {
    if DesktopIcons.runRecoveryHelperIfRequested() { return }

    // A second copy opened from a build folder must not claim the same Finder setting.
    let existing = NSRunningApplication.runningApplications(
        withBundleIdentifier: Bundle.main.bundleIdentifier ?? "jp.orbitdesk.mac"
    ).first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }
    guard existing == nil else { return }

    let application = NSApplication.shared
    let controller = DesktopController()
    application.setActivationPolicy(.accessory)
    application.delegate = controller
    withExtendedLifetime(controller) { application.run() }
}
