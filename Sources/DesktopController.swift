import AppKit
import ServiceManagement

@MainActor
final class DesktopController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum ContentMode: String {
        case desktop, dock
    }
    private static let modeKey = "orbitContentMode"
    private static let motionKey = "orbitMotionStyle"
    private static let namesKey = "orbitShowsNames"
    private let legacyObserver = SMAppService.loginItem(identifier: "jp.orbitdesk.mac.launchObserver")
    private static let legacyObserverKey = "orbitLegacyLaunchObserverEnabled"
    private static let loginConfiguredKey = "orbitLoginConfigured"
    private var showsNames: Bool
    private var mode: ContentMode
    private var motionStyle: MotionStyle
    private let dock = DockItems()
    private var dockIDs: [URL] = []
    private var dockFilter = DockFilter()
    private var dockPicker: DockSelectionController?
    private var renderedDockIcons: [URL: NSImage] = [:]
    private let desktopURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    private let icons = DesktopIcons()
    private let menu = NSMenu()
    private lazy var tileMenuImage: NSImage? = {
        let image = Bundle.main.image(forResource: "TileMotion")
        image?.size = NSSize(width: 17, height: 17)
        image?.isTemplate = true
        return image
    }()
    private var instanceLock: FileHandle?
    private var status: NSStatusItem!
    private var panel: DesktopPanel?
    private var files: DesktopFiles?
    private var items: [URL] = []
    private var selected: URL?
    private static let reversedKey = "orbitReverseTiles"
    private static let staggeredKey = "orbitStaggerTiles"
    private var tilesReversed = UserDefaults.standard.bool(forKey: DesktopController.reversedKey)
    private var tilesStaggered = UserDefaults.standard.bool(forKey: DesktopController.staggeredKey)
    private static let partialKey = "orbitPauseWhenPartlyCovered"
    private static let fullKey = "orbitPauseWhenFullyCovered"
    private var pauseOnPartial = UserDefaults.standard.bool(forKey: DesktopController.partialKey)
    private var pauseOnFull = UserDefaults.standard.bool(forKey: DesktopController.fullKey)
    private var coverageTimer: Timer?
    private var pausedByWindows = false
    private var paused = false
    private var hasListing = false
    private var iconLeaseRequested = false
    private var leaseGeneration = 0
    private var directoryError: Error?
    private var iconError: Error?
    private var grantedDirectory: URL?
    private var directorySession = 0

    override init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [Self.namesKey: true])
        showsNames = defaults.bool(forKey: Self.namesKey)
        let savedMode = defaults.string(forKey: Self.modeKey).flatMap(ContentMode.init(rawValue:))
        let savedMotion = defaults.string(forKey: Self.motionKey).flatMap(MotionStyle.init(rawValue:))
        motionStyle = savedMotion ?? (savedMode == .desktop ? .orbit : .tiles)
        mode = motionStyle == .tiles ? .dock : savedMode ?? .dock
        super.init()
        if savedMode == .desktop && motionStyle == .tiles {
            defaults.set(ContentMode.dock.rawValue, forKey: Self.modeKey)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                guard let lock = try await SingleInstance.acquire() else {
                    NSApp.terminate(nil)
                    return
                }
                instanceLock = lock
                startDesktop()
            } catch {
                showMessage("OrbitDesk を起動できませんでした", text: error.localizedDescription)
                NSApp.terminate(nil)
            }
        }
    }

    private func startDesktop() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.autosaveName = "OrbitDesk"
        status.isVisible = true
        if let button = status.button {
            if let image = Bundle.main.image(forResource: "OrbitStatus") {
                image.size = NSSize(width: 20, height: 16)
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "OrbitDesk"
            }
            button.setAccessibilityLabel("OrbitDesk")
            button.toolTip = "OrbitDesk"
        }
        menu.autoenablesItems = false
        menu.delegate = self
        status.menu = menu
        configureDisplay()
        startCurrentMode()
        configureCoverageMonitoring()
        configureLoginOnFirstLaunch()
        configureLegacyObserver()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard instanceLock != nil else { return }
        configureDisplay()
    }

    private func configureDisplay() {
        // Finder has a single Desktop directory. Show one orbit on the menu-bar display.
        guard let screen = NSScreen.screens.first else {
            panel?.close()
            panel = nil
            releaseIcons()
            return
        }
        let frame = motionStyle == .tiles ? screen.frame : screen.visibleFrame
        if let panel {
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            panel.orbit.setMotionStyle(motionStyle)
            return
        }
        renderedDockIcons.removeAll()
        let window = DesktopPanel(screen: screen)
        if window.frame != frame { window.setFrame(frame, display: false) }
        panel = window
        let orbit = window.orbit
        orbit.configureTiles(reversed: tilesReversed, staggered: tilesStaggered)
        configureNames(in: orbit)
        orbit.onOpen = { [weak self] url in
            guard let self else { return }
            if mode == .dock { dock.open(url) }
            else if !NSWorkspace.shared.open(url) {
                showMessage("ファイルを開けませんでした", text: url.lastPathComponent)
            }
        }
        orbit.onContextMenu = { [weak self, weak orbit] url, point in
            guard let self, let orbit else { return }
            if mode == .dock {
                dock.menu(for: url)?.popUp(positioning: nil, at: point, in: orbit)
                return
            }
            let menu = FileContextMenu.make(for: url)
            menu.addItem(.separator())
            let finder = menu.addItem(withTitle: "Finderのすべての項目を表示…", action: #selector(showFinderMenu(_:)), keyEquivalent: "")
            finder.target = self
            finder.representedObject = url
            menu.popUp(positioning: nil, at: point, in: orbit)
        }
        orbit.onSelectionChange = { [weak self] url in
            self?.selected = url
            if self?.mode == .desktop { self?.files?.setFocusedItem(url) }
        }
        orbit.onVisibleItemsChange = { [weak self, weak orbit] urls in
            guard let orbit else { return }
            self?.refreshPreviews(urls, in: orbit)
        }
        orbit.setMotionStyle(motionStyle)
        orbit.setItems(items)
        orbit.setPaused(paused || pausedByWindows)
        window.displayOverlay()
        acquireIconsIfReady()
    }

    private func configureNames(in orbit: OrbitView) {
        orbit.showsNames = showsNames
        orbit.setAccessibilityLabel(mode == .desktop ? "デスクトップのファイル" : "Dockのアイコン")
        if mode == .dock {
            orbit.nameForItem = { [weak self] id in self?.dock.name(for: id) }
        } else {
            orbit.nameForItem = nil
        }
    }

    @objc private func useDesktop() { show(.desktop, motion: .orbit) }
    @objc private func useDock() { show(.dock, motion: motionStyle) }
    @objc private func useOrbit() { show(mode, motion: .orbit) }
    @objc private func useTiles() { show(.dock, motion: .tiles) }

    private func show(_ source: ContentMode, motion: MotionStyle) {
        let sourceChanged = mode != source
        guard sourceChanged || motionStyle != motion else { return }
        mode = source
        motionStyle = motion
        UserDefaults.standard.set(source.rawValue, forKey: Self.modeKey)
        UserDefaults.standard.set(motion.rawValue, forKey: Self.motionKey)
        if sourceChanged { startCurrentMode() }
        configureDisplay()
    }

    private func startCurrentMode() {
        directorySession += 1
        dockPicker?.close()
        dockPicker = nil
        dockIDs.removeAll()
        files?.stop()
        files = nil
        dock.stop()
        directoryError = nil
        hasListing = false
        items.removeAll()
        selected = nil
        renderedDockIcons.removeAll()
        if let orbit = panel?.orbit {
            orbit.setItems([])
            configureNames(in: orbit)
        }
        status.button?.toolTip = "OrbitDesk"
        if mode == .desktop {
            startReading(grantedDirectory ?? desktopURL)
        } else {
            let session = directorySession
            dock.start { [weak self] ids in
                guard let self, directorySession == session, mode == .dock else { return }
                dockIDs = ids
                hasListing = true
                updateDockOrbit()
                if let dockPicker, dockPicker.window?.isVisible == true {
                    dockPicker.update(ids: ids)
                }
                acquireIconsIfReady()
            }
        }
    }

    private func updateDockOrbit() {
        items = dockFilter.displayed(from: dockIDs)
        if let orbit = panel?.orbit {
            orbit.setItems(items)
            refreshPreviews(orbit.visibleItems, in: orbit)
        }
    }

    @objc private func chooseDockItems() {
        guard mode == .dock else { return }
        if dockPicker?.window?.isVisible != true {
            dockPicker = DockSelectionController(
                filter: dockFilter, ids: dockIDs,
                name: { [weak self] id in self?.dock.name(for: id) ?? id.lastPathComponent },
                icon: { [weak self] id in self?.dock.image(for: id) },
                apply: { [weak self] filter in
                    guard let self, mode == .dock else { return }
                    dockFilter = filter
                    filter.save()
                    updateDockOrbit()
                })
        }
        NSApp.activate()
        dockPicker?.showWindow(nil)
        dockPicker?.window?.makeKeyAndOrderFront(nil)
    }

    private func startReading(_ directory: URL) {
        directorySession += 1
        let session = directorySession
        files?.stop()
        let source = DesktopFiles(directory: directory)
        files = source
        var firstListing = true
        source.start(onChange: { [weak self] urls in
            guard let self, directorySession == session else { return }
            directoryError = nil
            hasListing = true
            items = urls
            if let orbit = panel?.orbit {
                orbit.setItems(urls)
                if firstListing {
                    firstListing = false
                    refreshPreviews(orbit.visibleItems, in: orbit)
                    files?.setFocusedItem(orbit.selectedItem)
                }
            }
            acquireIconsIfReady()
        }, onError: { [weak self] error in
            guard let self, directorySession == session else { return }
            hasListing = false
            directoryError = error
            items = []
            panel?.orbit.setItems([])
            releaseIcons()
            status.button?.toolTip = "OrbitDesk — デスクトップを読み込めません"
        })
    }

    private func refreshPreviews(_ urls: [URL], in orbit: OrbitView) {
        if mode == .dock {
            let current = Set(urls)
            renderedDockIcons = renderedDockIcons.filter { current.contains($0.key) }
            for id in urls {
                guard let image = dock.image(for: id), renderedDockIcons[id] !== image else { continue }
                renderedDockIcons[id] = image
                orbit.updatePreview(image, for: id)
            }
            return
        }
        let session = directorySession
        files?.loadThumbnails(for: urls, in: orbit) { [weak self, weak orbit] url, image in
            guard self?.directorySession == session else { return }
            orbit?.updatePreview(image, for: url)
        }
    }

    private func acquireIconsIfReady() {
        guard hasListing, panel != nil, !iconLeaseRequested else { return }
        iconLeaseRequested = true
        let generation = leaseGeneration
        icons.hide { [weak self] result in
            guard let self, leaseGeneration == generation else { return }
            switch result {
            case .success:
                iconError = nil
                status.button?.toolTip = "OrbitDesk"
            case .failure(let error):
                iconError = error
                status.button?.toolTip = "OrbitDesk — 元のアイコンを隠せませんでした"
            }
        }
    }

    private func releaseIcons() {
        guard iconLeaseRequested else { return }
        leaseGeneration += 1
        iconLeaseRequested = false
        iconError = nil
        icons.restore()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        item("OrbitDesk \(version)（ビルド \(build)）", enabled: false)
        menu.addItem(.separator())
        let contentMenu = NSMenu(title: "回転対象")
        contentMenu.autoenablesItems = false
        item("デスクトップのファイル", #selector(useDesktop), in: contentMenu).state = mode == .desktop ? .on : .off
        item("Dockのアプリ", #selector(useDock), in: contentMenu).state = mode == .dock ? .on : .off
        item("回転対象").submenu = contentMenu
        let motionMenu = NSMenu(title: "動きのモード")
        motionMenu.autoenablesItems = false
        let orbit = item("回転", #selector(useOrbit), in: motionMenu)
        orbit.image = status.button?.image
        orbit.state = motionStyle == .orbit ? .on : .off
        let tiles = item("斜めタイル", #selector(useTiles), in: motionMenu)
        tiles.image = tileMenuImage
        tiles.state = motionStyle == .tiles ? .on : .off
        item("動きのモード").submenu = motionMenu
        if motionStyle == .tiles {
            let tileMenu = NSMenu()
            tileMenu.autoenablesItems = false
            item("右下に流す", #selector(flowDownRight), in: tileMenu).state = tilesReversed ? .off : .on
            item("左上に流す", #selector(flowUpLeft), in: tileMenu).state = tilesReversed ? .on : .off
            tileMenu.addItem(.separator())
            item("行を半個ずつずらす", #selector(toggleStagger), in: tileMenu).state = tilesStaggered ? .on : .off
            item("タイルの流れ方").submenu = tileMenu
        }
        item("ファイル名・アプリ名を表示", #selector(toggleNames)).state = showsNames ? .on : .off
        let coverageMenu = NSMenu()
        coverageMenu.autoenablesItems = false
        item("一部が隠れたら停止", #selector(togglePartial), in: coverageMenu).state = pauseOnPartial ? .on : .off
        item("全面が隠れたら停止", #selector(toggleFull), in: coverageMenu).state = pauseOnFull ? .on : .off
        item(pausedByWindows ? "ウィンドウによる自動停止中" : "ウィンドウによる自動停止").submenu = coverageMenu
        menu.addItem(.separator())
        if directoryError != nil {
            item("デスクトップを読み込めません", enabled: false)
            item("デスクトップを選択して許可…", #selector(chooseDesktop))
            item("読み込みを再試行", #selector(retryReading))
        } else if !hasListing {
            item(mode == .desktop ? "デスクトップを読み込み中…" : "Dockを読み込み中…", enabled: false)
        } else {
            if mode == .dock {
                let count = dockFilter.selectedOnly ? "Dockのアプリ \(dockIDs.count)件中 \(items.count)件を表示" : "Dockのアプリ \(dockIDs.count)件を表示"
                item(count, enabled: false)
                if !AXIsProcessTrusted() {
                    item("Dockから直接読み込む権限を許可…", #selector(allowDockAccess))
                }
                item("流すDockアプリを選ぶ…", #selector(chooseDockItems))
            } else {
                item("全\(items.count)項目", enabled: false)
            }
            if !items.isEmpty {
                let movement = motionStyle == .orbit ? "回転" : "タイルの流れ"
                item(paused ? "\(movement)を再開" : "\(movement)を一時停止", #selector(togglePause))
                if selected != nil { item("選択を解除", #selector(clearSelection)) }
            }
            if iconError != nil {
                item("元のアイコンの非表示を再試行", #selector(retryHiding))
                item("非表示にできなかった理由…", #selector(showIconError))
            }
        }
        menu.addItem(.separator())
        let observerTitle = legacyObserver.status == .requiresApproval ? "旧版の起動を最新版に切替（許可が必要）…" : "旧版の起動を最新版に切り替える"
        item(observerTitle, #selector(toggleLegacyObserver)).state = legacyObserver.status == .enabled ? .on : .off
        let login = SMAppService.mainApp.status
        let title = login == .requiresApproval ? "ログイン時に起動（許可が必要）…" : "ログイン時に起動"
        item(title, #selector(toggleLogin)).state = login == .enabled ? .on : .off
        item("OrbitDesk を終了", #selector(quit), key: "q")
    }

    @discardableResult
    private func item(_ title: String, _ action: Selector? = nil, key: String = "", enabled: Bool = true, in parent: NSMenu? = nil) -> NSMenuItem {
        let entry = (parent ?? menu).addItem(withTitle: title, action: action, keyEquivalent: key)
        entry.target = self
        entry.isEnabled = enabled
        return entry
    }

    @objc private func allowDockAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    @objc private func showFinderMenu(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { FinderMenu.show(for: url) }
    }

    private var isInstalled: Bool {
        let locations = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        return locations.contains { $0.standardizedFileURL == Bundle.main.bundleURL.deletingLastPathComponent().standardizedFileURL }
    }

    private func configureLegacyObserver() {
        guard isInstalled, UserDefaults.standard.object(forKey: Self.legacyObserverKey) as? Bool != false else { return }
        switch legacyObserver.status {
        case .enabled, .requiresApproval:
            break
        default:
            // A bundled login item can report notFound until its first registration.
            setLegacyObserverEnabled(true)
        }
    }

    @objc private func toggleLegacyObserver() {
        if legacyObserver.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        } else {
            setLegacyObserverEnabled(legacyObserver.status != .enabled)
        }
    }

    private func setLegacyObserverEnabled(_ enabled: Bool) {
        do {
            if enabled { try legacyObserver.register() }
            else { try legacyObserver.unregister() }
            UserDefaults.standard.set(enabled, forKey: Self.legacyObserverKey)
        } catch {
            if legacyObserver.status != .requiresApproval {
                showMessage("旧版の起動を切り替える設定を変更できませんでした", text: error.localizedDescription)
            }
        }
    }

    private func configureLoginOnFirstLaunch() {
        guard isInstalled, !UserDefaults.standard.bool(forKey: Self.loginConfiguredKey) else { return }
        switch SMAppService.mainApp.status {
        case .enabled, .requiresApproval:
            UserDefaults.standard.set(true, forKey: Self.loginConfiguredKey)
        default:
            setLoginEnabled(true)
        }
    }

    private func setLoginEnabled(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            UserDefaults.standard.set(true, forKey: Self.loginConfiguredKey)
        } catch {
            showMessage("ログイン時の起動設定を変更できませんでした", text: error.localizedDescription)
        }
    }

    @objc private func toggleLogin() {
        if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        } else {
            setLoginEnabled(SMAppService.mainApp.status != .enabled)
        }
    }

    @objc private func toggleNames() {
        showsNames.toggle()
        UserDefaults.standard.set(showsNames, forKey: Self.namesKey)
        panel?.orbit.showsNames = showsNames
    }

    @objc private func clearSelection() { panel?.orbit.clearSelection() }

    @objc private func togglePause() {
        paused.toggle()
        panel?.orbit.setPaused(paused || pausedByWindows)
    }

    @objc private func flowDownRight() { setTileOptions(reversed: false, staggered: tilesStaggered) }
    @objc private func flowUpLeft() { setTileOptions(reversed: true, staggered: tilesStaggered) }
    @objc private func toggleStagger() { setTileOptions(reversed: tilesReversed, staggered: !tilesStaggered) }

    private func setTileOptions(reversed: Bool, staggered: Bool) {
        tilesReversed = reversed
        tilesStaggered = staggered
        UserDefaults.standard.set(reversed, forKey: Self.reversedKey)
        UserDefaults.standard.set(staggered, forKey: Self.staggeredKey)
        panel?.orbit.configureTiles(reversed: reversed, staggered: staggered)
    }

    @objc private func togglePartial() {
        pauseOnPartial.toggle()
        UserDefaults.standard.set(pauseOnPartial, forKey: Self.partialKey)
        configureCoverageMonitoring()
    }

    @objc private func toggleFull() {
        pauseOnFull.toggle()
        UserDefaults.standard.set(pauseOnFull, forKey: Self.fullKey)
        configureCoverageMonitoring()
    }

    private func configureCoverageMonitoring() {
        coverageTimer?.invalidate()
        coverageTimer = nil
        refreshCoverage()
        guard pauseOnPartial || pauseOnFull else { return }
        let timer = Timer(timeInterval: 0.5, target: self, selector: #selector(refreshCoverage), userInfo: nil, repeats: true)
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        coverageTimer = timer
    }

    @objc private func refreshCoverage() {
        let coverage: WindowCoverage = pauseOnPartial || pauseOnFull ? (panel?.windowCoverage() ?? .none) : .none
        let stop = (coverage == .partial && pauseOnPartial) || (coverage == .full && pauseOnFull)
        guard stop != pausedByWindows else { return }
        pausedByWindows = stop
        panel?.orbit.setPaused(paused || stop)
    }

    @objc private func retryHiding() {
        releaseIcons()
        acquireIconsIfReady()
    }

    @objc private func retryReading() {
        startReading(grantedDirectory ?? desktopURL)
    }

    @objc private func chooseDesktop() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.directoryURL = desktopURL
        picker.prompt = "このフォルダを使用"
        picker.message = "ファイルをプレビューするため、デスクトップフォルダを選択してください。"
        NSApp.activate(ignoringOtherApps: true)
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard url.resolvingSymlinksInPath().standardizedFileURL.path == desktopURL.resolvingSymlinksInPath().standardizedFileURL.path else {
            showMessage("デスクトップを選択してください", text: desktopURL.path)
            return
        }
        grantedDirectory?.stopAccessingSecurityScopedResource()
        grantedDirectory = url.startAccessingSecurityScopedResource() ? url : nil
        startReading(url)
    }

    @objc private func showIconError() {
        if let iconError { showMessage("元のアイコンを隠せませんでした", text: iconError.localizedDescription) }
    }

    private func showMessage(_ title: String, text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "閉じる")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        coverageTimer?.invalidate()
        directorySession += 1
        files?.stop()
        dock.stop()
        panel?.close()
        releaseIcons()
        grantedDirectory?.stopAccessingSecurityScopedResource()
    }
}
