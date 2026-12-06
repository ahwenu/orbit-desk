import AppKit

MainActor.assumeIsolated {
    if DesktopIcons.runRecoveryHelperIfRequested() { return }

    let application = NSApplication.shared
    let controller = DesktopController()
    application.setActivationPolicy(.accessory)
    application.delegate = controller
    withExtendedLifetime(controller) { application.run() }
}
