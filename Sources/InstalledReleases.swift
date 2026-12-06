import Foundation
import Security

struct AppVersion: Comparable {
    let release: String
    let build: String

    init?(_ bundle: Bundle?) {
        guard let release = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = bundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return nil }
        self.release = release
        self.build = build
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        let order = lhs.release.compare(rhs.release, options: .numeric)
        return (order == .orderedSame ? lhs.build.compare(rhs.build, options: .numeric) : order) == .orderedAscending
    }
}

enum InstalledReleases {
    static func newerInstallation(than current: AppVersion, identifier: String, requirement: SecRequirement?) -> URL? {
        guard let requirement else { return nil }
        let fm = FileManager.default
        var highest = current
        var newest: URL?
        for directory in fm.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask]) {
            let entries = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
            for url in entries where url.pathExtension.lowercased() == "app" {
                guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                      let bundle = Bundle(url: url), bundle.bundleIdentifier == identifier,
                      let version = AppVersion(bundle), highest < version else { continue }
                var code: SecStaticCode?
                guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                      SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else { continue }
                highest = version
                newest = url
            }
        }
        return newest
    }
}
