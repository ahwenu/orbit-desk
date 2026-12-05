import AppKit
import Darwin
import Quartz

private struct FileMenuError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// The action belongs to the clicked filesystem object, even if the orbit moves.
private struct FileMenuTarget {
    let url: URL
    let isDirectory: Bool
    let isSymbolicLink: Bool
    private let device: dev_t
    private let inode: ino_t

    init(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw POSIXError(.ENOENT) }
        self.url = url
        isDirectory = info.st_mode & S_IFMT == S_IFDIR
        isSymbolicLink = info.st_mode & S_IFMT == S_IFLNK
        device = info.st_dev
        inode = info.st_ino
    }

    func verify() throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_dev == device, info.st_ino == inode else {
            throw FileMenuError("この項目は移動、削除、または置き換えられました。")
        }
    }
}

@MainActor
private final class FileActionItem: NSMenuItem {
    private let perform: () throws -> Void

    init(_ title: String, action: @escaping () throws -> Void) {
        perform = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @objc private func run() {
        do { try perform() } catch { FileContextMenu.report(error) }
    }
}

private final class FileActionMenu: NSMenu {
    var sharingPicker: NSSharingServicePicker?
}

@MainActor
enum FileContextMenu {
    private static var previewWindow: NSPanel?

    static func make(for url: URL) -> NSMenu {
        let menu = FileActionMenu(title: url.lastPathComponent)
        guard let target = try? FileMenuTarget(url) else {
            menu.addItem(withTitle: "項目が見つかりません", action: nil, keyEquivalent: "")
            return menu
        }
        func add(_ title: String, to parent: NSMenu = menu, _ action: @escaping () throws -> Void) {
            parent.addItem(FileActionItem(title) {
                try target.verify()
                try action()
            })
        }
        let workspace = NSWorkspace.shared
        add("開く") {
            guard workspace.open(url) else { throw FileMenuError("この項目を開けませんでした。") }
        }
        let defaultApp = workspace.urlForApplication(toOpen: url)?.standardizedFileURL
        let applications = Set(workspace.urlsForApplications(toOpen: url).map(\.standardizedFileURL))
        let openWith = NSMenu()
        func appName(_ app: URL) -> String {
            (FileManager.default.displayName(atPath: app.path) as NSString).deletingPathExtension
        }
        let ordered = applications.sorted {
            if $0 == defaultApp { return $1 != defaultApp }
            if $1 == defaultApp { return false }
            return appName($0).localizedStandardCompare(appName($1)) == .orderedAscending
        }
        for app in ordered {
            let title = appName(app) + (app == defaultApp ? "（デフォルト）" : "")
            add(title, to: openWith) {
                workspace.open([url], withApplicationAt: app, configuration: .init()) { _, error in
                    if let error { DispatchQueue.main.async { report(error) } }
                }
            }
        }
        if !openWith.items.isEmpty { menu.addItem(submenu("このアプリケーションで開く", openWith)) }
        add("クイックルック") { try preview(url) }
        add("Finder で表示") { workspace.activateFileViewerSelecting([url]) }
        add("情報を見る") { try showInformation(url) }
        menu.addItem(.separator())

        let parent = url.deletingLastPathComponent()
        if FileManager.default.isWritableFile(atPath: parent.path) {
            add("名前を変更…") { try rename(target) }
            add("複製") {
                workspace.duplicate([url]) { result, error in
                    guard result[url] != nil else {
                        DispatchQueue.main.async { report(error ?? FileMenuError("複製できませんでした。")) }
                        return
                    }
                }
            }
            add("エイリアスを作成") { try FileMenuOperations.makeAlias(to: url) }
            add("圧縮") { try ArchiveJob(target: target).start() }
        }
        add("コピー") {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.writeObjects([url as NSURL]) else { throw FileMenuError("ファイルをコピーできませんでした。") }
        }
        let picker = NSSharingServicePicker(items: [url])
        menu.sharingPicker = picker
        let share = picker.standardShareMenuItem
        share.title = "共有…"
        menu.addItem(share)
        if let tags = try? FileMenuOperations.tags(of: url), FileManager.default.isWritableFile(atPath: url.path) {
            let tagMenu = NSMenu()
            for tag in tags {
                add(tag, to: tagMenu) { try FileMenuOperations.setTag(tag, included: false, on: url) }
                tagMenu.items.last?.state = .on
            }
            if !tags.isEmpty { tagMenu.addItem(.separator()) }
            add("タグを追加…", to: tagMenu) {
                guard let value = input("タグを追加", file: url, value: "", confirm: "追加") else { return }
                try target.verify()
                let tag = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tag.isEmpty else { throw FileMenuError("タグ名を入力してください。") }
                try FileMenuOperations.setTag(tag, included: true, on: url)
            }
            menu.addItem(submenu("タグ", tagMenu))
        }
        if FileManager.default.isWritableFile(atPath: parent.path) {
            menu.addItem(.separator())
            add("ゴミ箱に入れる") { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        }
        return menu
    }

    private static func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    fileprivate static func report(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "ファイル操作を完了できませんでした"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "閉じる")
        NSApp.activate()
        alert.runModal()
    }

    private static func input(_ title: String, file: URL, value: String, confirm: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = file.lastPathComponent
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 325, height: 24))
        field.stringValue = value
        field.setAccessibilityLabel(title)
        alert.accessoryView = field
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "キャンセル")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private static func rename(_ target: FileMenuTarget) throws {
        guard let name = input("名前を変更", file: target.url, value: target.url.lastPathComponent, confirm: "変更") else { return }
        try target.verify()
        try FileMenuOperations.rename(target.url, to: name)
    }

    private static func showInformation(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .fileSizeKey, .isDirectoryKey, .creationDateKey, .contentModificationDateKey, .tagNamesKey])
        var details = ["種類　" + (values.localizedTypeDescription ?? "ファイル"), "場所　" + url.deletingLastPathComponent().path]
        if values.isDirectory != true, let size = values.fileSize {
            details.append("サイズ　" + ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        for (name, date) in [("作成日", values.creationDate), ("変更日", values.contentModificationDate)] {
            if let date { details.append(name + "　" + DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short)) }
        }
        if let tags = values.tagNames, !tags.isEmpty { details.append("タグ　" + tags.joined(separator: "、")) }
        let alert = NSAlert()
        alert.messageText = url.lastPathComponent
        alert.informativeText = details.joined(separator: "\n")
        alert.icon = NSWorkspace.shared.icon(forFile: url.path)
        alert.addButton(withTitle: "閉じる")
        NSApp.activate()
        alert.runModal()
    }

    private static func preview(_ url: URL) throws {
        if let panel = previewWindow, panel.isVisible, let view = panel.contentView as? QLPreviewView {
            view.previewItem = url as NSURL
            panel.title = url.lastPathComponent
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let screen = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 900, height: 650)
        let size = NSSize(width: min(780, screen.width * 0.85), height: min(590, screen.height * 0.8))
        let frame = NSRect(origin: .zero, size: size)
        guard let view = QLPreviewView(frame: frame, style: .normal) else { throw FileMenuError("クイックルックを開けませんでした。") }
        let panel = NSPanel(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = url.lastPathComponent
        view.shouldCloseWithWindow = true
        panel.contentView = view
        view.previewItem = url as NSURL
        previewWindow = panel
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }
}

private enum FileMenuOperations {
    static func rename(_ source: URL, to name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.utf8.contains(0) else {
            throw FileMenuError("スラッシュやコロンを含まないファイル名を入力してください。")
        }
        if source.lastPathComponent == name { return }
        let destination = source.deletingLastPathComponent().appendingPathComponent(name)
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw FileMenuError("同じ名前の項目がすでにあります。") }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func tags(of url: URL) throws -> [String] {
        // A fresh URL prevents cached resource values from obscuring Finder edits.
        try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
    }

    static func setTag(_ tag: String, included: Bool, on url: URL) throws {
        var names = try tags(of: url)
        if included {
            if names.contains(tag) { return }
            names.append(tag)
        } else { names.removeAll { $0 == tag } }
        try (url as NSURL).setResourceValue(names, forKey: .tagNamesKey)
    }

    static func stagingDirectory(for source: URL) throws -> URL {
        try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: source, create: true)
    }

    static func makeAlias(to source: URL) throws {
        let staging = try stagingDirectory(for: source)
        defer { try? FileManager.default.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent("Alias")
        let data = try source.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(data, to: temporary)
        try publish(temporary, beside: source, suffix: "のエイリアス")
    }

    // Publish only a finished file, atomically, without replacing any existing entry.
    static func publish(_ temporary: URL, beside source: URL, suffix: String) throws {
        for number in 1...Int.max {
            let disambiguator = number == 1 ? "" : " \(number)"
            let ending = disambiguator + suffix
            var base = source.lastPathComponent
            while base.utf8.count + ending.utf8.count > Int(NAME_MAX) { base.removeLast() }
            let destination = source.deletingLastPathComponent().appendingPathComponent(base + ending)
            if renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return }
            if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}

@MainActor
private final class ArchiveJob: NSObject {
    private let target: FileMenuTarget
    private let process = Process()
    private let alert = NSAlert()
    private var cancelled = false

    init(target: FileMenuTarget) { self.target = target }

    func start() throws {
        let url = target.url
        let staging = try FileMenuOperations.stagingDirectory(for: url)
        let archive = staging.appendingPathComponent("Archive.zip")
        if target.isSymbolicLink {
            // ditto dereferences a symlink passed as its top-level source.
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.currentDirectoryURL = url.deletingLastPathComponent()
            process.arguments = ["-q", "-y", archive.path, "./" + url.lastPathComponent]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            var arguments = ["-c", "-k", "--sequesterRsrc"]
            if target.isDirectory { arguments.append("--keepParent") }
            process.arguments = arguments + [url.path, archive.path]
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [self] _ in
            DispatchQueue.main.async {
                defer {
                    self.alert.window.close()
                    self.process.terminationHandler = nil
                    try? FileManager.default.removeItem(at: staging)
                }
                guard !self.cancelled else { return }
                do {
                    guard self.process.terminationStatus == 0 else { throw FileMenuError("圧縮できませんでした。空き容量とアクセス権を確認してください。") }
                    try self.target.verify()
                    try FileMenuOperations.publish(archive, beside: url, suffix: ".zip")
                } catch { FileContextMenu.report(error) }
            }
        }
        do { try process.run() } catch {
            process.terminationHandler = nil
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        let indicator = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 280, height: 14))
        indicator.style = .bar
        indicator.isIndeterminate = true
        indicator.startAnimation(nil)
        alert.messageText = "圧縮中"
        alert.informativeText = url.lastPathComponent
        alert.accessoryView = indicator
        let button = alert.addButton(withTitle: "キャンセル")
        button.target = self
        button.action = #selector(cancel)
        NSApp.activate()
        alert.window.center()
        alert.window.makeKeyAndOrderFront(nil)
    }

    @objc private func cancel() {
        cancelled = true
        if process.isRunning { process.terminate() }
        alert.window.orderOut(nil)
    }
}
