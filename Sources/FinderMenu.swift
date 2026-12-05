import AppKit
import ApplicationServices

/// Finder owns its installed extensions, Quick Actions and provider-specific items.
@MainActor
enum FinderMenu {
    static func show(for url: URL) {
        guard AXIsProcessTrusted() else {
            let alert = NSAlert()
            alert.messageText = "Finderのメニューを表示"
            alert.informativeText = "選択したファイルのFinderメニューを直接開くには、「アクセシビリティ」でOrbitDeskを許可してください。「Finderで選択」を押すと、Finderでそのファイルを右クリックできます。"
            alert.addButton(withTitle: "Finderで選択")
            alert.addButton(withTitle: "アクセスを許可…")
            alert.addButton(withTitle: "キャンセル")
            NSApp.activate(ignoringOtherApps: true)
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                NSWorkspace.shared.activateFileViewerSelecting([url])
            case .alertSecondButtonReturn:
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            default: break
            }
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        Task { @MainActor in
            for _ in 0..<15 {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
                      finder.isActive else { continue }
                let app = AXUIElementCreateApplication(finder.processIdentifier)
                guard let item = selectedElement(for: url, in: app) else { continue }
                if AXUIElementPerformAction(item, kAXShowMenuAction as CFString) == .success { return }
                break
            }
            let alert = NSAlert()
            alert.messageText = "Finderでファイルを選択しました"
            alert.informativeText = "「\(url.lastPathComponent)」をFinderで右クリックすると、すべての項目が表示されます。"
            alert.addButton(withTitle: "閉じる")
            alert.runModal()
        }
    }

    private static func attribute(_ item: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(item, name as CFString, &value)
        return value
    }

    private static func selectedElement(for url: URL, in app: AXUIElement) -> AXUIElement? {
        guard let rawWindow = attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(rawWindow) == AXUIElementGetTypeID() else { return nil }
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        var queue: [(AXUIElement, Bool)] = [(rawWindow as! AXUIElement, false)]
        var visited = Set<CFHashCode>()
        while let (item, isSelected) = queue.popLast(), visited.count < 400 {
            guard visited.insert(CFHash(item)).inserted else { continue }
            let selected = isSelected || attribute(item, kAXSelectedAttribute) as? Bool == true
            if selected, let candidate = attribute(item, kAXURLAttribute) as? URL,
               candidate.standardizedFileURL.resolvingSymlinksInPath().path == path {
                var actions: CFArray?
                AXUIElementCopyActionNames(item, &actions)
                if (actions as? [String])?.contains(kAXShowMenuAction) == true { return item }
            }
            let selectedItems = (attribute(item, kAXSelectedChildrenAttribute) as? [AXUIElement] ?? [])
                + (attribute(item, kAXSelectedRowsAttribute) as? [AXUIElement] ?? [])
            if !selectedItems.isEmpty {
                queue.append(contentsOf: selectedItems.map { ($0, true) })
            } else if let children = attribute(item, kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf: children.reversed().map { ($0, selected) })
            }
        }
        return nil
    }
}
