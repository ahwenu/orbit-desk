import Foundation

struct DockFilter {
    private static let preferenceKey = "orbitDockFilter"

    var selectedOnly: Bool
    var selectedIDs: Set<URL>

    init(defaults: UserDefaults = .standard) {
        let values = defaults.dictionary(forKey: Self.preferenceKey)
        selectedOnly = values?["selectedOnly"] as? Bool ?? false
        let strings = values?["selectedIDs"] as? [String] ?? []
        selectedIDs = Set(strings.compactMap(Self.rememberedApplication))
    }

    // Keep the existing slashless file URL identity across Dock APIs and launches.
    // A remembered app may be unmounted or removed from Dock. Disk validation is
    // performed by DockItems only when an application is actually presented.
    static func applicationID(for url: URL) -> URL? {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host?.lowercased() == "localhost",
              url.pathExtension.lowercased() == "app", url.path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: false)
    }

    private static func rememberedApplication(_ string: String) -> URL? {
        guard let url = URL(string: string) else { return nil }
        if url.scheme == "orbitdesk-dock", url.host == "occurrence" {
            // Old releases gave duplicate Dock entries a separate occurrence URL.
            let path = url.path.drop(while: { $0 == "/" })
            guard let slash = path.firstIndex(of: "/"), Int(path[..<slash]) != nil,
                  let target = URL(string: String(path[path.index(after: slash)...])) else { return nil }
            return applicationID(for: target)
        }
        return applicationID(for: url)
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set([
            "selectedOnly": selectedOnly,
            "selectedIDs": selectedIDs.map(\.absoluteString).sorted()
        ], forKey: Self.preferenceKey)
    }

    func displayed(from ids: [URL]) -> [URL] {
        selectedOnly ? ids.filter(selectedIDs.contains) : ids
    }
}
