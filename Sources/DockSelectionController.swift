import AppKit

@MainActor
final class DockSelectionController: NSWindowController, NSSearchFieldDelegate {
    private let name: (URL) -> String
    private let icon: (URL) -> NSImage?
    private let apply: (DockFilter) -> Void
    private var saved: DockFilter
    private var draft: DockFilter
    private var ids: [URL]
    private var page = 0
    private struct Row { let id: URL; let caption: String; let height: CGFloat }
    private var pages: [[Row]] = []
    private var rowButtons: [URL: ChoiceButton] = [:]

    private let content = PickerContent()
    private let brand = NSImageView()
    private let all = ActionButton("すべて")
    private let custom = ActionButton("選んだアプリ")
    private let search = NSSearchField()
    private let count = NSTextField(labelWithString: "")
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let previous = ActionButton("前へ")
    private let next = ActionButton("次へ")
    private let pagination = NSTextField(labelWithString: "")
    private let cancel = ActionButton("キャンセル")
    private let confirm = ActionButton("適用", primary: true)

    init(filter: DockFilter, ids: [URL], name: @escaping (URL) -> String,
         icon: @escaping (URL) -> NSImage?, apply: @escaping (DockFilter) -> Void) {
        saved = filter
        draft = filter
        self.ids = ids
        self.name = name
        self.icon = icon
        self.apply = apply

        let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1024, height: 768)
        let size = NSSize(width: min(560, visible.width - 20), height: min(520, visible.height - 52))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "表示するDockアプリ"
        window.contentMinSize = NSSize(width: min(360, size.width), height: min(280, size.height))
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.contentView = content
        brand.image = Bundle.main.image(forResource: "OrbitDesk") ?? NSApp.applicationIconImage
        brand.imageScaling = .scaleProportionallyUpOrDown
        brand.setAccessibilityElement(false)
        count.alignment = .right
        count.textColor = .secondaryLabelColor
        count.font = .systemFont(ofSize: 12)
        count.lineBreakMode = .byWordWrapping
        count.maximumNumberOfLines = 2
        search.placeholderString = "Dockのアプリを検索"
        search.setAccessibilityLabel("Dockのアプリを検索")
        search.delegate = self
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        pagination.alignment = .center
        pagination.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        pagination.textColor = .secondaryLabelColor
        for view in [brand, all, custom, count, search, empty, previous, pagination, next, cancel, confirm] as [NSView] {
            content.addSubview(view)
        }
        for (button, action) in [(all, #selector(setMode(_:))), (custom, #selector(setMode(_:))),
                                 (previous, #selector(turnPage(_:))), (next, #selector(turnPage(_:))),
                                 (cancel, #selector(discard)), (confirm, #selector(commit))] {
            button.target = self
            button.action = action
        }
        all.setAccessibilityRole(.radioButton)
        custom.setAccessibilityRole(.radioButton)
        cancel.keyEquivalent = "\u{1b}"
        confirm.keyEquivalent = "\r"
        window.defaultButtonCell = confirm.cell as? NSButtonCell
        window.initialFirstResponder = search
        content.resized = { [weak self] in self?.reload(preservingAnchor: true) }
        window.center()
        reload()
    }

    required init?(coder: NSCoder) { nil }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible != true {
            draft = saved
            search.stringValue = ""
            page = 0
            reload()
        }
        super.showWindow(sender)
    }

    func update(ids: [URL]) {
        self.ids = ids
        reload(preservingAnchor: true)
    }

    func controlTextDidChange(_ notification: Notification) {
        page = 0
        reload()
    }

    @objc private func setMode(_ sender: NSButton) {
        draft.selectedOnly = sender === custom
        reload()
    }

    @objc private func turnPage(_ sender: NSButton) {
        page += sender === next ? 1 : -1
        reload()
    }

    @objc private func toggle(_ sender: ChoiceButton) {
        // An unchecked exception in "all" starts with the currently available set.
        // Switching to "selected" directly retains the user's last explicit subset.
        if !draft.selectedOnly {
            draft.selectedIDs.formUnion(ids)
            draft.selectedOnly = true
        }
        if draft.selectedIDs.remove(sender.id) == nil { draft.selectedIDs.insert(sender.id) }
        reload()
    }

    @objc private func discard() { close() }

    @objc private func commit() {
        saved = draft
        apply(saved)
        close()
    }

    private func reload(preservingAnchor: Bool = false) {
        let anchor = preservingAnchor && pages.indices.contains(page) ? pages[page].first?.id : nil
        let width = content.bounds.width, height = content.bounds.height
        let margin: CGFloat = width < 420 ? 12 : 20
        let span = width - 2 * margin
        let compact = width < 490
        let buttonHeight: CGFloat = 30
        let actionY = height - margin - buttonHeight
        let navY = actionY
        let top: CGFloat = height < 340 ? 85 : 93
        let available = max(32, navY - top - 8)

        brand.frame = NSRect(x: margin, y: 11, width: 29, height: 29)
        all.frame = NSRect(x: margin + 38, y: 10, width: 69, height: buttonHeight)
        custom.frame = NSRect(x: all.frame.maxX + 3, y: 10, width: 94, height: buttonHeight)
        search.frame = NSRect(x: margin, y: 53, width: span, height: 26)
        let confirmed = draft.selectedIDs.count
        let absent = draft.selectedIDs.subtracting(ids).count
        count.stringValue = !draft.selectedOnly ? "全\(ids.count)アプリ" :
            absent > 0 ? "\(confirmed)件選択\nDock外 \(absent)件" : "\(confirmed)件を選択"
        let countHeight: CGFloat = draft.selectedOnly && absent > 0 ? 32 : 16
        count.frame = NSRect(x: custom.frame.maxX + 6, y: 25 - countHeight / 2,
                             width: max(20, width - margin - custom.frame.maxX - 6), height: countHeight)
        all.setActive(!draft.selectedOnly)
        custom.setActive(draft.selectedOnly)

        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = ids.filter { query.isEmpty || name($0).localizedStandardContains(query) }
        pages = []
        var used: CGFloat = 0
        for id in matches {
            for (index, caption) in ChoiceButton.parts(of: name(id), width: span, height: available).enumerated() {
                let rowHeight = min(available, ChoiceButton.height(for: caption, width: span))
                if pages.isEmpty || index > 0 || used + rowHeight > available {
                    pages.append([])
                    used = 0
                }
                pages[pages.count - 1].append(Row(id: id, caption: caption, height: rowHeight))
                used += rowHeight
            }
        }
        if let anchor, let index = pages.firstIndex(where: { $0.contains(where: { $0.id == anchor }) }) { page = index }
        page = min(max(0, page), max(0, pages.count - 1))
        let visible = pages.isEmpty ? [] : pages[page]
        let shown = Set(visible.map(\.id))
        for id in Array(rowButtons.keys) where !shown.contains(id) {
            rowButtons.removeValue(forKey: id)?.removeFromSuperview()
        }
        var y = top
        for row in visible {
            let id = row.id
            let button: ChoiceButton
            if let existing = rowButtons[id] {
                button = existing
            } else {
                button = ChoiceButton(id: id, target: self, action: #selector(toggle(_:)))
                rowButtons[id] = button
                content.addSubview(button)
            }
            button.frame = NSRect(x: margin, y: y, width: span, height: row.height)
            button.show(name: name(id), caption: row.caption, image: icon(id), checked: !draft.selectedOnly || draft.selectedIDs.contains(id))
            y += row.height
        }
        empty.isHidden = !visible.isEmpty
        empty.stringValue = query.isEmpty ? "Dockにアプリがありません" : "一致するアプリがありません"
        empty.frame = NSRect(x: margin, y: top + (available - 30) / 2, width: span, height: 30)

        let hideNavigation = pages.count < 2
        previous.isHidden = hideNavigation
        pagination.isHidden = hideNavigation
        next.isHidden = hideNavigation
        previous.isEnabled = page > 0
        next.isEnabled = page + 1 < pages.count
        pagination.stringValue = "\(page + 1) / \(pages.count)"
        pagination.setAccessibilityLabel("全\(pages.count)ページ中\(page + 1)ページ")
        previous.frame = NSRect(x: margin, y: navY, width: compact ? 43 : 54, height: buttonHeight)
        pagination.frame = NSRect(x: previous.frame.maxX + 3, y: navY + 6, width: compact ? 40 : 56, height: 20)
        next.frame = NSRect(x: pagination.frame.maxX + 3, y: navY, width: compact ? 43 : 54, height: buttonHeight)
        confirm.frame = NSRect(x: width - margin - 72, y: actionY, width: 72, height: buttonHeight)
        cancel.frame = NSRect(x: confirm.frame.minX - 7 - 90, y: actionY, width: 90, height: buttonHeight)
        window?.recalculateKeyViewLoop()
    }
}

private final class PickerContent: NSView {
    var resized: (() -> Void)?
    override var isFlipped: Bool { true }
    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        if newSize != old { resized?() }
    }
}

private class PickerButton: NSButton {
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        performClick(nil)
        return true
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        if isEnabled { alphaValue = flag ? 0.70 : 1 }
    }
}

private final class ActionButton: PickerButton {
    private let plate = NSImageView()
    private let caption: NSTextField
    private let normal: NSImage?
    private let primary: NSImage?
    private let isPrimary: Bool

    init(_ label: String, primary: Bool = false) {
        self.isPrimary = primary
        caption = NSTextField(labelWithString: label)
        self.normal = Self.plate("PickerButton")
        self.primary = Self.plate("PickerPrimary")
        super.init(frame: .zero)
        title = ""
        isBordered = false
        focusRingType = .default
        setAccessibilityLabel(label)
        caption.alignment = .center
        caption.font = .systemFont(ofSize: 13, weight: .medium)
        caption.setAccessibilityElement(false)
        plate.imageScaling = .scaleAxesIndependently
        plate.setAccessibilityElement(false)
        addSubview(plate)
        addSubview(caption)
        setActive(false)
    }
    required init?(coder: NSCoder) { nil }

    private static func plate(_ name: String) -> NSImage? {
        guard let image = Bundle.main.image(forResource: name)?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: 112, height: 30)
        image.capInsets = NSEdgeInsets(top: 9, left: 13, bottom: 9, right: 13)
        image.resizingMode = .stretch
        return image
    }

    func setActive(_ active: Bool) {
        state = active ? .on : .off
        plate.image = active || isPrimary ? primary : normal
        caption.textColor = active || isPrimary ? .white : NSColor(srgbRed: 0.11, green: 0.13, blue: 0.17, alpha: 1)
        setAccessibilityValue(active ? 1 : 0)
    }

    override func layout() {
        super.layout()
        plate.frame = bounds
        caption.frame = CGRect(x: 1, y: (bounds.height - 18) / 2, width: max(0, bounds.width - 2), height: 18)
    }


    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.45 } }
}

private final class ChoiceButton: PickerButton {
    let id: URL
    private let check = NSImageView()
    private let itemIcon = NSImageView()
    private let caption = NSTextField(wrappingLabelWithString: "")
    private static let font = NSFont.systemFont(ofSize: 14)
    private static let measuringLabel: NSTextField = {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = font
        return label
    }()

    init(id: URL, target: AnyObject, action: Selector) {
        self.id = id
        super.init(frame: .zero)
        self.target = target
        self.action = action
        title = ""
        isBordered = false
        focusRingType = .default
        setAccessibilityRole(.checkBox)
        check.imageScaling = .scaleProportionallyUpOrDown
        itemIcon.imageScaling = .scaleProportionallyUpOrDown
        caption.font = Self.font
        for view in [check, itemIcon, caption] as [NSView] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
    }
    required init?(coder: NSCoder) { nil }

    static func height(for name: String, width: CGFloat) -> CGFloat {
        measuringLabel.stringValue = name
        let box = NSRect(x: 0, y: 0, width: max(10, width - 80), height: CGFloat.greatestFiniteMagnitude)
        return max(40, ceil(measuringLabel.cell?.cellSize(forBounds: box).height ?? 18) + 12)
    }

    // A single unusually long Dock title may be taller than the entire list.
    // Page its text at grapheme boundaries while retaining one selection identity.
    static func parts(of name: String, width: CGFloat, height available: CGFloat) -> [String] {
        guard height(for: name, width: width) > available else { return [name] }
        var remaining = name[...]
        var sections: [String] = []
        while !remaining.isEmpty {
            let prefix = sections.isEmpty ? "" : "…"
            if height(for: prefix + remaining, width: width) <= available {
                sections.append(prefix + remaining)
                break
            }
            var low = 1, high = remaining.count, fitting = 1
            while low <= high {
                let n = (low + high) / 2
                if height(for: prefix + remaining.prefix(n) + "…", width: width) <= available {
                    fitting = n
                    low = n + 1
                } else {
                    high = n - 1
                }
            }
            sections.append(prefix + remaining.prefix(fitting) + "…")
            remaining = remaining.dropFirst(fitting)
        }
        return sections
    }

    func show(name: String, caption text: String, image: NSImage?, checked: Bool) {
        state = checked ? .on : .off
        check.image = Bundle.main.image(forResource: checked ? "PickerCheckOn" : "PickerCheckOff")
        itemIcon.image = image
        caption.stringValue = text
        setAccessibilityLabel(name)
        setAccessibilityValue(checked ? 1 : 0)
        toolTip = name
    }

    override func layout() {
        super.layout()
        check.frame = NSRect(x: 4, y: (bounds.height - 18) / 2, width: 18, height: 18)
        itemIcon.frame = NSRect(x: 32, y: (bounds.height - 30) / 2, width: 30, height: 30)
        let width = max(10, bounds.width - 80)
        let textHeight = min(bounds.height, ceil(caption.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width,
                                                                                       height: .greatestFiniteMagnitude)).height ?? 18))
        caption.frame = NSRect(x: 74, y: (bounds.height - textHeight) / 2, width: width, height: textHeight)
    }

}
