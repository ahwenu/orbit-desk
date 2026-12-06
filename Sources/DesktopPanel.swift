import AppKit

final class DesktopPanel: NSPanel {
    let orbit: OrbitView
    private var inputTimer: Timer?
    private var desktopMouseMonitor: Any?
    private var clickSurface: PreviewInputPanel?
    private var lastSurfaceCheck = -Double.infinity
    private var lastSurfacePoint = NSPoint.zero
    private var desktopExposed = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen) {
        let frame = screen.visibleFrame
        orbit = OrbitView(frame: NSRect(origin: .zero, size: frame.size))
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "OrbitDesk"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        collectionBehavior = [.stationary, .canJoinAllSpaces, .ignoresCycle, .fullScreenNone]
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
        contentView = orbit
        setFrame(frame, display: true)
        initialFirstResponder = orbit
        clickSurface = PreviewInputPanel(desktop: self)
    }

    func displayOverlay() {
        orderFrontRegardless()
        guard inputTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.updateInputRegion()
        }
        RunLoop.main.add(timer, forMode: .common)
        inputTimer = timer
        updateInputRegion()
        desktopMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.routeExternalClick(event)
        }
    }

    private func routeExternalClick(_ event: NSEvent) {
        guard let cgEvent = event.cgEvent, let display = NSScreen.screens.first else { return }
        let point = cgEvent.location
        let screenPoint = NSPoint(x: point.x, y: display.frame.maxY - point.y)
        let local = orbit.convert(convertPoint(fromScreen: screenPoint), from: nil)
        let isContextClick = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
        guard display.visibleFrame.contains(screenPoint), orbit.bounds.contains(local) else {
            orbit.clearSelection()
            return
        }
        guard orbit.containsPreview(at: local), clickIsOnDesktop(cgEvent, at: point) else {
            orbit.clearSelection()
            return
        }
        if isContextClick {
            orbit.showFileMenu(at: local)
        } else {
            orbit.handleExternalMouseDown(at: local)
        }
    }

    // Show Desktop can send a visible thumbnail's click to the previously
    // active app with no target window. Its normal windows have slid offscreen.
    // A Finder document window, like any other app window, keeps its own clicks.
    private func clickIsOnDesktop(_ event: CGEvent, at point: CGPoint) -> Bool {
        let target = CGWindowID(event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))
        if target == CGWindowID(windowNumber) { return true }
        if target != kCGNullWindowID,
           let entry = (CGWindowListCopyWindowInfo(.optionIncludingWindow, target) as? [[String: Any]])?.first,
           let level = entry[kCGWindowLayer as String] as? Int {
            return level <= self.level.rawValue
        }
        return !normalWindowCovers(point)
    }

    private func normalWindowCovers(_ point: CGPoint) -> Bool {
        normalWindowBounds().contains { $0.contains(point) }
    }

    func windowCoverage() -> WindowCoverage {
        guard let screen, let top = NSScreen.screens.first?.frame.maxY else { return .none }
        let visible = screen.visibleFrame
        let desktop = CGRect(x: visible.minX, y: top - visible.maxY, width: visible.width, height: visible.height)
        return WindowCoverage.classify(desktop: desktop, windows: normalWindowBounds())
    }

    private func normalWindowBounds() -> [CGRect] {
        // Query the current Space independently of the desktop panel, which is
        // itself off-screen when a different app occupies a full-screen Space.
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { entry in
            guard let level = entry[kCGWindowLayer as String] as? Int, level == NSWindow.Level.normal.rawValue,
                  (entry[kCGWindowAlpha as String] as? CGFloat ?? 1) > 0,
                  (entry[kCGWindowNumber as String] as? Int) != clickSurface?.windowNumber,
                  let raw = entry[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = raw["X"], let y = raw["Y"], let width = raw["Width"], let height = raw["Height"]
            else { return nil }
            return CGRect(x: x, y: y, width: width, height: height)
        }
    }

    private func updateInputRegion() {
        let screenPoint = NSEvent.mouseLocation
        let local = orbit.convert(convertPoint(fromScreen: screenPoint), from: nil)
        // The moving wall extends behind the system bars. Desktop input stays
        // inside the usable area so the Dock and the menu bar own their clicks.
        let screen = self.screen
        let hitsPreview = screen?.visibleFrame.contains(screenPoint) == true && orbit.containsPreview(at: local)
        if ignoresMouseEvents == hitsPreview { ignoresMouseEvents = !hitsPreview }
        guard hitsPreview, let top = NSScreen.screens.first?.frame.maxY else {
            clickSurface?.hideSurface()
            lastSurfaceCheck = -.infinity
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastSurfaceCheck > 0.12 || hypot(screenPoint.x - lastSurfacePoint.x, screenPoint.y - lastSurfacePoint.y) > 6 {
            desktopExposed = !normalWindowCovers(CGPoint(x: screenPoint.x, y: top - screenPoint.y))
            lastSurfaceCheck = now
            lastSurfacePoint = screenPoint
        }
        if desktopExposed { clickSurface?.follow(screenPoint) }
        else { clickSurface?.hideSurface() }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            let point = orbit.convert(event.locationInWindow, from: nil)
            let context = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            NSApp.preventWindowOrdering()
            if context { orbit.showFileMenu(at: point) }
            else { orbit.handleExternalMouseDown(at: point) }
            return
        }
        super.sendEvent(event)
    }

    fileprivate func receiveSurfaceClick(_ event: NSEvent) {
        guard let surface = clickSurface else { return }
        let screenPoint = surface.convertPoint(toScreen: event.locationInWindow)
        let local = orbit.convert(convertPoint(fromScreen: screenPoint), from: nil)
        if event.type == .rightMouseDown || event.modifierFlags.contains(.control) {
            orbit.showFileMenu(at: local)
        } else {
            orbit.handleExternalMouseDown(at: local)
        }
    }

    override func close() {
        inputTimer?.invalidate()
        inputTimer = nil
        clickSurface?.close()
        clickSurface = nil
        if let desktopMouseMonitor { NSEvent.removeMonitor(desktopMouseMonitor) }
        desktopMouseMonitor = nil
        super.close()
    }
}


// Show Desktop can bypass input to windows at the desktop-icon level. Keep the
// drawing there, and supply a small normal-level mouse target only under the
// pointer over an exposed thumbnail. Other apps retain their ordinary stacking.
private final class PreviewInputPanel: NSPanel {
    private weak var desktop: DesktopPanel?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(desktop: DesktopPanel) {
        self.desktop = desktop
        super.init(contentRect: NSRect(x: 0, y: 0, width: 16, height: 16),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        // Zero-alpha pixels are click-through in WindowServer.
        backgroundColor = NSColor.black.withAlphaComponent(0.012)
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isFloatingPanel = false
        level = .normal
        collectionBehavior = [.stationary, .canJoinAllSpaces, .ignoresCycle, .fullScreenNone]
        setAccessibilityElement(false)
        contentView?.setAccessibilityElement(false)
    }

    func follow(_ point: NSPoint) {
        let origin = NSPoint(x: floor(point.x) - 8, y: floor(point.y) - 8)
        if frame.origin != origin { setFrameOrigin(origin) }
        if !isVisible { orderBack(nil) }
    }

    func hideSurface() {
        if isVisible { orderOut(nil) }
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            NSApp.preventWindowOrdering()
            desktop?.receiveSurfaceClick(event)
        default: super.sendEvent(event)
        }
    }
}
