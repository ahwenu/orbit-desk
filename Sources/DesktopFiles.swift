import AppKit
import CoreServices
import QuickLookThumbnailing

// FSEventStreamCreate can synchronously open a protected or remote directory.
// All stream lifecycle calls stay on this serial queue, including a stop requested during setup.
private final class DesktopDirectoryWatch: @unchecked Sendable {
    private final class Callback {
        let event: @MainActor () -> Void
        init(_ event: @escaping @MainActor () -> Void) { self.event = event }
    }

    private let queue = DispatchQueue(label: "OrbitDesk.directoryWatch", qos: .utility)
    private var stream: FSEventStreamRef?

    init(directory: URL, onEvent: @escaping @MainActor () -> Void, onReady: @escaping @MainActor (Bool) -> Void) {
        queue.async { [self] in
            let callback = Callback(onEvent)
            var context = FSEventStreamContext(
                version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
                retain: { value in value.map { UnsafeRawPointer(Unmanaged<Callback>.fromOpaque($0).retain().toOpaque()) } },
                release: { value in if let value { Unmanaged<Callback>.fromOpaque(value).release() } },
                copyDescription: nil
            )
            let candidate = FSEventStreamCreate(
                nil, { _, info, _, _, _, _ in
                    guard let info else { return }
                    MainActor.assumeIsolated { Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue().event() }
                },
                &context, [directory.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.15, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)
            )
            withExtendedLifetime(callback) {}
            if let candidate {
                FSEventStreamSetDispatchQueue(candidate, .main)
                if FSEventStreamStart(candidate) {
                    stream = candidate
                } else {
                    FSEventStreamInvalidate(candidate)
                    FSEventStreamRelease(candidate)
                }
            }
            let watching = stream != nil
            DispatchQueue.main.async { onReady(watching) }
        }
    }

    func stop() {
        queue.async { [self] in
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }
}

@MainActor
final class DesktopFiles {
    private struct Version: Equatable {
        let modified: Date?
        let created: Date?
        let size: Int?
        let identifier: AnyHashable?
    }

    private struct Entry: Equatable {
        let url: URL
        let version: Version
    }

    // Hold one detailed bitmap. The compact cache continues to serve all orbit slots.
    private enum FocusedPreview {
        case loading(UUID, QLThumbnailGenerator.Request)
        case ready(NSImage)
        case unavailable
    }

    let directory: URL
    private let scanQueue = DispatchQueue(label: "OrbitDesk.directory", qos: .utility)
    private let images = NSCache<NSURL, NSImage>()
    private var versions: [URL: Version] = [:]
    private var visible: [URL] = []
    private var focusedItem: URL?
    private var focusedPreview: FocusedPreview?
    private weak var recipient: AnyObject?
    private var delivered: Set<URL> = []
    // An edited or shrinking control can keep its existing pixels until a replacement arrives.
    private var awaitingReplacement: Set<URL> = []
    private var pending: [URL: (id: UUID, request: QLThumbnailGenerator.Request, fallback: NSImage)] = [:]
    private var watch: DesktopDirectoryWatch?
    private var retryTimer: Timer?
    private var scheduledScan: DispatchWorkItem?
    private var session = UUID()
    private var isScanning = false
    private var needsScan = false
    private var firstSnapshot = true
    private var lastError: NSError?
    private var onChange: (([URL]) -> Void)?
    private var onError: ((Error) -> Void)?
    private var onImage: ((URL, NSImage) -> Void)?

    init(directory: URL) {
        self.directory = directory
        images.totalCostLimit = 48 * 1024 * 1024
        images.countLimit = 96
    }

    func start(onChange: @escaping ([URL]) -> Void, onError: @escaping (Error) -> Void) {
        stop()
        self.onChange = onChange
        self.onError = onError
        setRetryInterval(2)
        scan()
    }

    private func startWatchingIfNeeded() {
        guard watch == nil else { return }
        let currentSession = session
        watch = DesktopDirectoryWatch(directory: directory, onEvent: { [weak self] in
            guard let self, session == currentSession else { return }
            scheduleScan()
        }, onReady: { [weak self] watching in
            guard let self, session == currentSession, watching else { return }
            setRetryInterval(15)
            // Cover changes between the first successful listing and stream registration.
            scan()
        })
    }

    private func setRetryInterval(_ interval: TimeInterval) {
        retryTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    deinit { watch?.stop() }

    func stop() {
        watch?.stop()
        watch = nil
        retryTimer?.invalidate()
        retryTimer = nil
        scheduledScan?.cancel()
        scheduledScan = nil
        session = UUID()
        needsScan = false
        isScanning = false
        firstSnapshot = true
        lastError = nil
        for request in pending.values { QLThumbnailGenerator.shared.cancel(request.request) }
        pending.removeAll()
        discardFocusedPreview()
        focusedItem = nil
        images.removeAllObjects()
        versions.removeAll()
        visible.removeAll()
        delivered.removeAll()
        awaitingReplacement.removeAll()
        recipient = nil
        onChange = nil
        onError = nil
        onImage = nil
    }

    private func scheduleScan() {
        scheduledScan?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scan() }
        scheduledScan = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    private func scan() {
        guard onChange != nil else { return }
        if isScanning {
            needsScan = true
            return
        }
        isScanning = true
        let currentSession = session
        let directory = directory
        scanQueue.async { [weak self] in
            let result = Result { try Self.list(directory) }
            DispatchQueue.main.async {
                guard let self, self.session == currentSession else { return }
                self.isScanning = false
                switch result {
                case .success(let entries):
                    self.startWatchingIfNeeded()
                    self.accept(entries)
                case .failure(let error):
                    let nsError = error as NSError
                    if self.lastError?.domain != nsError.domain || self.lastError?.code != nsError.code {
                        self.lastError = nsError
                        self.onError?(error)
                    }
                }
                if self.needsScan {
                    self.needsScan = false
                    self.scan()
                }
            }
        }
    }

    nonisolated private static func list(_ directory: URL) throws -> [Entry] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey, .fileSizeKey, .fileResourceIdentifierKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        )
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return Entry(url: url, version: Version(
                modified: values?.contentModificationDate, created: values?.creationDate,
                size: values?.fileSize, identifier: values?.fileResourceIdentifier as? AnyHashable
            ))
        }.sorted { a, b in
            let order = a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent)
            return order == .orderedSame ? a.url.path < b.url.path : order == .orderedAscending
        }
    }

    private func accept(_ entries: [Entry]) {
        let next = Dictionary(uniqueKeysWithValues: entries.map { ($0.url, $0.version) })
        let changed = versions.keys.filter { versions[$0] != next[$0] }
        guard firstSnapshot || lastError != nil || versions != next else { return }
        firstSnapshot = false
        lastError = nil
        versions = next
        for url in changed {
            if url == focusedItem {
                discardFocusedPreview()
                if next[url] == nil { focusedItem = nil }
            }
            if delivered.remove(url) != nil, next[url] != nil { awaitingReplacement.insert(url) }
            images.removeObject(forKey: url as NSURL)
            if let request = pending.removeValue(forKey: url) { QLThumbnailGenerator.shared.cancel(request.request) }
        }
        onChange?(entries.map(\.url))
        // A content edit can leave the set of controls exactly the same.
        deliverMissingImages()
    }

    /// Retained controls keep their pictures. A replacement view receives a full replay.
    func loadThumbnails(for urls: [URL], in recipient: AnyObject, onImage: @escaping (URL, NSImage) -> Void) {
        visible = urls.filter { versions[$0] != nil }
        let wanted = Set(visible)
        if let focusedItem, !wanted.contains(focusedItem) { discardFocusedPreview() }
        if self.recipient === recipient {
            delivered.formIntersection(wanted)
            awaitingReplacement.formIntersection(wanted)
        } else {
            delivered.removeAll()
            awaitingReplacement.removeAll()
        }
        self.recipient = recipient
        self.onImage = onImage
        for url in Array(pending.keys) where !wanted.contains(url) {
            if let request = pending.removeValue(forKey: url) { QLThumbnailGenerator.shared.cancel(request.request) }
        }
        deliverMissingImages()
    }

    private func deliverMissingImages() {
        guard recipient != nil, let onImage else { return }
        for url in visible where versions[url] != nil && delivered.insert(url).inserted {
            if url == focusedItem, case .ready(let detail) = focusedPreview {
                awaitingReplacement.remove(url)
                onImage(url, detail)
                continue
            }
            if let image = images.object(forKey: url as NSURL) {
                awaitingReplacement.remove(url)
                onImage(url, image)
                continue
            }
            if let generation = pending[url] {
                if !awaitingReplacement.contains(url) { onImage(url, generation.fallback) }
                continue
            }
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: 256, height: 256),
                scale: 2, representationTypes: .thumbnail
            )
            let requestID = UUID()
            pending[url] = (requestID, request, icon)
            if !awaitingReplacement.contains(url) { onImage(url, icon) }
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] thumbnail, _ in
                DispatchQueue.main.async {
                    guard let self, self.pending[url]?.id == requestID else { return }
                    self.pending.removeValue(forKey: url)
                    let image = thumbnail?.nsImage ?? icon
                    let cost = thumbnail.map { $0.cgImage.bytesPerRow * $0.cgImage.height } ?? 32_768
                    self.images.setObject(image, forKey: url as NSURL, cost: cost)
                    let replacesOldImage = self.awaitingReplacement.remove(url) != nil
                    // A compact request may finish after the focused representation.
                    if url == self.focusedItem, case .ready = self.focusedPreview { return }
                    if self.recipient != nil, thumbnail != nil || replacesOldImage { self.onImage?(url, image) }
                }
            }
        }
        loadFocusedPreviewIfNeeded()
    }

    func setFocusedItem(_ url: URL?) {
        guard url != focusedItem else { return }
        if let previous = focusedItem, case .ready = focusedPreview, delivered.remove(previous) != nil {
            // The view releases the large bitmap as this file returns to the orbit.
            awaitingReplacement.insert(previous)
        }
        discardFocusedPreview()
        focusedItem = url
        deliverMissingImages()
    }

    private func discardFocusedPreview() {
        if case .loading(_, let request) = focusedPreview { QLThumbnailGenerator.shared.cancel(request) }
        focusedPreview = nil
    }

    private func loadFocusedPreviewIfNeeded() {
        guard focusedPreview == nil, let url = focusedItem, visible.contains(url),
              versions[url] != nil, recipient != nil else { return }
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 640, height: 640),
            scale: 2, representationTypes: .thumbnail
        )
        let id = UUID()
        focusedPreview = .loading(id, request)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] thumbnail, _ in
            DispatchQueue.main.async {
                guard let self, case .loading(let activeID, _) = self.focusedPreview, activeID == id else { return }
                guard let thumbnail else {
                    self.focusedPreview = .unavailable
                    return
                }
                let image = thumbnail.nsImage
                self.focusedPreview = .ready(image)
                if self.recipient != nil { self.onImage?(url, image) }
            }
        }
    }
}
