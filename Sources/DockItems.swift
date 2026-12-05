import AppKit
@preconcurrency import ApplicationServices

private struct DockEntry {
    let id: URL
    let name: String
    let element: AXUIElement?

    func matches(_ other: Self) -> Bool {
        id == other.id && name == other.name && (element != nil) == (other.element != nil)
    }
}

private enum DockListing {
    static func snapshot() -> [DockEntry] {
        if AXIsProcessTrusted(), let real = accessibleItems() { return real }
        let preferences = UserDefaults.standard.persistentDomain(forName: "com.apple.dock") ?? [:]
        return preferenceItems(preferences, running: NSWorkspace.shared.runningApplications)
    }

    private static func application(at url: URL?, name: String?, element: AXUIElement? = nil) -> DockEntry? {
        guard let url, let id = DockFilter.applicationID(for: url),
              let attributes = try? id.resourceValues(forKeys: [.isDirectoryKey, .isApplicationKey]),
              attributes.isDirectory == true, attributes.isApplication == true,
              let bundle = Bundle(url: id), let executable = bundle.executableURL else { return nil }
        // Finder uses FNDR. Some launchable bundles omit CFBundlePackageType.
        if let type = bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String,
           type != "APPL", !(type == "FNDR" && bundle.bundleIdentifier == "com.apple.finder") { return nil }
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: executable.path, isDirectory: &isDirectory),
              !isDirectory.boolValue, files.isExecutableFile(atPath: executable.path) else { return nil }
        let title = name.flatMap { $0.isEmpty ? nil : $0 } ?? (files.displayName(atPath: id.path) as NSString).deletingPathExtension
        return DockEntry(id: id, name: title, element: element)
    }

    private static func attribute(_ item: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(item, name as CFString, &value)
        return value
    }

    private static func accessibleItems() -> [DockEntry]? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.35)
        guard let containers = attribute(app, kAXChildrenAttribute) as? [AXUIElement],
              let list = containers.first(where: { attribute($0, kAXRoleAttribute) as? String == kAXListRole }),
              let children = attribute(list, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXURLAttribute, kAXIdentifierAttribute] as CFArray
        var result: [DockEntry] = []
        var seen = Set<URL>()
        for item in children {
            var response: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(item, keys, [], &response) == .success,
                  let values = response as? [AnyObject], values.count == 5,
                  values[0] as? String == kAXDockItemRole, values[1] as? String == kAXApplicationDockItemSubrole else { continue }
            let target = values[3] as? URL ?? (values[4] as? String).flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            if let entry = application(at: target, name: values[2] as? String, element: item), seen.insert(entry.id).inserted {
                result.append(entry)
            }
        }
        return result.isEmpty ? nil : result
    }

    // Without Accessibility permission, preserve the order in Dock's application sections.
    static func preferenceItems(_ preferences: [String: Any], running: [NSRunningApplication]) -> [DockEntry] {
        let finderURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")
            ?? URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true)
        func tiles(_ key: String) -> [DockEntry] {
            (preferences[key] as? [[String: Any]] ?? []).compactMap(tile)
        }
        let staticOnly = preferences["static-only"] as? Bool == true
        let showRecents = preferences["show-recents"] as? Bool ?? true
        var pinned = [application(at: finderURL, name: "Finder")].compactMap { $0 } + tiles("static-apps")
        if !staticOnly { pinned += tiles("persistent-apps") }
        let recents = showRecents && !staticOnly ? tiles("recent-apps") : []
        let registered = Set((pinned + recents).map(\.id))
        let runningItems = running.filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .sorted { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
            .compactMap { application(at: $0.bundleURL, name: $0.localizedName) }
            .filter { !registered.contains($0.id) }
        var seen = Set<URL>()
        return (pinned + runningItems + recents).filter { seen.insert($0.id).inserted }
    }

    private static func tile(_ item: [String: Any]) -> DockEntry? {
        guard item["tile-type"] as? String == "file-tile", let data = item["tile-data"] as? [String: Any] else { return nil }
        let address = data["file-data"] as? [String: Any]
        let raw = address?["_CFURLString"] as? String
        let name = data["file-label"] as? String
        if let raw {
            let url = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : URL(string: raw)
            guard let url, DockFilter.applicationID(for: url) != nil else { return nil }
            if FileManager.default.fileExists(atPath: url.path) { return application(at: url, name: name) }
        }
        // A moved application may have a stale path and still resolve via its bookmark or bundle ID.
        if let bookmark = data["book"] as? Data {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale),
               let entry = application(at: url, name: name) { return entry }
        }
        guard let identifier = data["bundle-identifier"] as? String else { return nil }
        return application(at: NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier), name: name)
    }
}

@MainActor
private final class DockCommand: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    @objc private func invoke() { handler() }
}

@MainActor
final class DockItems {
    private let reader = DispatchQueue(label: "OrbitDesk.dockListing", qos: .utility)
    private let images = NSCache<NSURL, NSImage>()
    private var ordered: [DockEntry] = []
    private var entries: [URL: DockEntry] = [:]
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var generation = UUID()
    private var reading = false
    private var delivered = false
    private var onChange: (([URL]) -> Void)?

    init() { images.countLimit = 48 }

    func start(onChange: @escaping ([URL]) -> Void) {
        stop()
        self.onChange = onChange
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        // Dock rearrangements and permission changes do not all emit workspace notifications.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        generation = UUID()
        reading = false
        delivered = false
        onChange = nil
        timer?.invalidate()
        timer = nil
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        observers.removeAll()
        images.removeAllObjects()
        entries.removeAll()
        ordered.removeAll()
    }

    private func refresh() {
        guard !reading, onChange != nil else { return }
        reading = true
        let generation = generation
        reader.async { [weak self] in
            let next = DockListing.snapshot()
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.reading = false
                let changed = !self.delivered || !self.ordered.elementsEqual(next, by: { $0.matches($1) })
                let lookup = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0) })
                for old in self.ordered where lookup[old.id].map({ !old.matches($0) }) ?? true {
                    self.images.removeObject(forKey: old.id as NSURL)
                }
                self.ordered = next
                self.entries = lookup
                self.delivered = true
                if changed { self.onChange?(next.map(\.id)) }
            }
        }
    }

    func name(for id: URL) -> String? { entries[id]?.name }

    func image(for id: URL) -> NSImage? {
        guard entries[id] != nil else { return nil }
        if let existing = images.object(forKey: id as NSURL) { return existing }
        let icon = NSWorkspace.shared.icon(forFile: id.path)
        images.setObject(icon, forKey: id as NSURL)
        return icon
    }

    func open(_ id: URL) {
        guard let entry = entries[id] else { return }
        NSWorkspace.shared.openApplication(at: id, configuration: .init()) { [weak self] _, error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                guard let self, let current = self.entries[id] else { return }
                let failure = { self.showError("このアプリを開けませんでした。", name: entry.name) }
                if let element = current.element { self.perform(kAXPressAction, on: element, onFailure: failure) }
                else { failure() }
            }
        }
    }

    func menu(for id: URL) -> NSMenu? {
        guard let item = entries[id] else { return nil }
        let menu = NSMenu(title: item.name)
        menu.addItem(DockCommand("開く") { [weak self] in self?.open(id) })
        menu.addItem(DockCommand("Finderで表示") { NSWorkspace.shared.activateFileViewerSelecting([id]) })
        if item.element != nil {
            menu.addItem(.separator())
            menu.addItem(DockCommand("Dockのメニューを表示") { [weak self] in
                // Let the local menu finish dismissing before Dock takes menu tracking.
                DispatchQueue.main.async {
                    guard let self, let current = self.entries[id], let element = current.element else { return }
                    self.perform(kAXShowMenuAction, on: element) { [weak self] in
                        self?.showError("Dockのメニューを開けませんでした。", name: current.name)
                    }
                }
            })
        }
        return menu
    }

    private func perform(_ action: String, on element: AXUIElement, onFailure: @escaping () -> Void) {
        let generation = generation
        reader.async { [weak self] in
            AXUIElementSetMessagingTimeout(element, 1)
            let result = AXUIElementPerformAction(element, action as CFString)
            if result == .success { return }
            if result == .cannotComplete, action == kAXShowMenuAction {
                var menu: CFTypeRef?
                AXUIElementCopyAttributeValue(element, "AXShownMenuUIElement" as CFString, &menu)
                if let menu, CFGetTypeID(menu) == AXUIElementGetTypeID() { return }
            }
            DispatchQueue.main.async {
                if self?.generation == generation { onFailure() }
            }
        }
    }

    private func showError(_ message: String, name: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = name
        alert.addButton(withTitle: "閉じる")
        NSApp.activate()
        alert.runModal()
    }
}
