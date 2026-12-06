import AppKit
import QuartzCore

enum MotionStyle: String {
    case orbit, tiles
}

private let fullTurn = 2.0 * Double.pi
private let selectionMagnification: CGFloat = 4
// OrbitLayout never shows a resting orbit picture wider than this, in points.
private let largestRestingOrbitSide: CGFloat = 158
private let focusSpringRate = 8.5
private let uncrowdedOrbitPeriod: TimeInterval = 43.2

private func interpolate(_ start: CGFloat, _ end: CGFloat, _ fraction: CGFloat) -> CGFloat {
    start + (end - start) * fraction
}

private struct FocusSpring {
    private(set) var value: CGFloat = 0
    private var velocity: CGFloat = 0

    init(_ value: CGFloat = 0) {
        self.value = value
    }

    // Analytic critically damped spring; retain velocity when a flight is interrupted.
    mutating func advance(toward target: CGFloat, elapsed: TimeInterval, decay: Double) -> Bool {
        let offset = value - target
        let advance = (velocity + focusSpringRate * offset) * elapsed
        value = target + (offset + advance) * decay
        velocity = (velocity - focusSpringRate * advance) * decay
        if abs(value - target) < 0.0002, abs(velocity) < 0.002 {
            value = target
            velocity = 0
            return false
        }
        return true
    }
}

private struct OrbitLayout {
    let bounds: CGRect
    var focusCenter: CGPoint
    var focusBounds: CGRect
    let capacity: Int
    let roomyCapacity: Int
    private let roomySide: CGFloat
    private let compactSide: CGFloat
    private let roomyRadius: CGSize
    private let expandedRadius: CGSize
    var density: CGFloat = 0
    var targetDensity: CGFloat = 0

    init(_ bounds: CGRect) {
        self.bounds = bounds
        focusCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        focusBounds = bounds
        let w = bounds.width
        let h = bounds.height
        let normal = min(158, max(60, min(w * 0.123, h * 0.173)))
        roomySide = normal
        let rx = max(0, min(w * 0.351, (w - normal - 44) * 0.46))
        let ry = max(0, min(h * 0.235, (h - normal - 88) * 0.37))
        roomyRadius = CGSize(width: rx, height: ry)
        roomyCapacity = min(12, max(4, 3 + Int((rx * 0.65 + ry * 1.4) / max(95, normal * 0.7))))

        // Reserve real caption width at either horizontal extreme and space for
        // the front picture plus its caption at the low point of the bank.
        let labelWidth = min(202, max(122, normal * 1.33))
        let a = max(rx, min(0.434 * w, (w - labelWidth - 22) / (2 * hypot(1, 0.085))))
        let b = max(ry, min(0.365 * h,
                            (h * 0.52 - normal * 0.43 - 34) / hypot(1, 0.35),
                            (h * 0.48 - normal * 0.36 - 12) / hypot(1, 0.35)))
        expandedRadius = CGSize(width: a, height: b)
        let circumference = Double.pi * (3 * (a + b) - sqrt((3 * a + b) * (a + 3 * b)))
        capacity = min(24, max(roomyCapacity, Int(circumference / max(152, normal * 1.25))))
        // Vertical neighbours are closest at the sides of the ellipse.
        let sideSpacing = 2 * b * sin(.pi / CGFloat(capacity))
        compactSide = max(60, min(normal * 0.88, (sideSpacing - 17) / 0.86))
    }

    var side: CGFloat { interpolate(roomySide, compactSide, density) }
    private var radiusX: CGFloat { interpolate(roomyRadius.width, expandedRadius.width, density) }
    private var radiusY: CGFloat { interpolate(roomyRadius.height, expandedRadius.height, density) }

    func targetDensity(for count: Int) -> CGFloat {
        guard capacity > roomyCapacity else { return 0 }
        return CGFloat(max(0, min(capacity, count) - roomyCapacity)) / CGFloat(capacity - roomyCapacity)
    }

    func period(for count: Int) -> TimeInterval {
        guard count > roomyCapacity else { return uncrowdedOrbitPeriod }
        // Faster near-full motion depends on the display, independently of how
        // many previews are now able to fit or whether a rear exchange is needed.
        return max(16, Double(roomyCapacity) * 3.04)
    }

    var compactLabelWidth: CGFloat { min(202, max(122, interpolate(roomySide, compactSide, targetDensity) * 1.33)) }
    var focusedLabelWidth: CGFloat { max(12, min(680, focusBounds.width - 24)) }

    // A slightly banked ellipse. The near side is lower, larger, and shifted left.
    func orbit(at phase: Double, lift: CGFloat) -> (point: CGPoint, depth: CGFloat) {
        // The ends of an ellipse otherwise bunch evenly spaced angles together.
        // Redistribute phase there; front and rear crossings stay at 0 and π.
        let openSkew = interpolate(0.63, 0.50, density)
        let bias = interpolate(0.26, 2 * openSkew + 0.2, lift)
        let angle = phase - 0.18 * density * (sin(2 * phase - bias) + sin(bias))
        let sideways = sin(angle)
        let forward = cos(angle)
        let x = bounds.midX + radiusX * (sideways - 0.085 * forward)
        let y = bounds.midY + bounds.height * 0.02 + radiusY * (0.35 * sideways - forward)
        // Keep a full ellipse behind a large selection. Its near side passes to
        // the left of the enlarged picture and its far side passes above it.
        let widest = max(0, (bounds.width - compactLabelWidth) / 2 - 10)
        let openX = bounds.midX + min(widest, radiusX * 1.12) * sin(angle - openSkew)
        let nearY = max(bounds.minY + side / 2 + 34, bounds.minY + bounds.height * (0.24 - 0.05 * density))
        let farY = min(bounds.maxY - side / 2 - 12, bounds.minY + bounds.height * (0.86 + 0.04 * density))
        let openTilt = interpolate(0.16, -0.22, density)
        let bank = (openTilt * sideways - forward) / hypot(1.0, openTilt)
        let openY = interpolate(nearY, max(nearY, farY), (bank + 1) / 2)
        return (CGPoint(x: interpolate(x, openX, lift), y: interpolate(y, openY, lift)), (forward + 1) / 2)
    }

    /// Fit around the fixed picture center. Normally the name sits below it;
    /// a Dock at the bottom can leave more room for a long name above it.
    func focusPlacement(aspect: CGFloat, captionHeight: CGFloat, normal: CGFloat) -> (diameter: CGFloat, nameAbove: Bool) {
        let horizontalRoom = min(focusCenter.x - focusBounds.minX, focusBounds.maxX - focusCenter.x) - 12
        let below = focusCenter.y - focusBounds.minY - 12
        let above = focusBounds.maxY - focusCenter.y - 12
        let caption = captionHeight + 4
        let imageWidth = min(1, aspect), imageHeight = 1 / max(1, aspect)
        let desired = min(normal * selectionMagnification, 2 * max(0, horizontalRoom) / imageWidth)
        let lowerLimit = 2 * min(below - caption, above) / imageHeight
        let upperLimit = 2 * min(below, above - caption) / imageHeight
        let nameAbove = lowerLimit < desired && upperLimit > lowerLimit + 1
        let withCaption = nameAbove ? upperLimit : lowerLimit
        // On a very short display an unusually long caption can span the
        // center. Keep a usable picture and fit the text separately in that case.
        let normalLimit = min(normal, 2 * min(below, above) / imageHeight)
        let diameter = max(1, min(desired, max(normalLimit, withCaption)))
        return (diameter, nameAbove)
    }

    func fittedCenter(_ center: CGPoint, picture: CGSize, captionHeight: CGFloat) -> CGPoint {
        let minX = bounds.minX + 12 + picture.width / 2
        let maxX = bounds.maxX - 12 - picture.width / 2
        let minY = bounds.minY + 16 + captionHeight + picture.height / 2
        let maxY = bounds.maxY - 12 - picture.height / 2
        return CGPoint(x: min(maxX, max(minX, center.x)), y: min(maxY, max(minY, center.y)))
    }

}

private final class OrbitFileControl: NSControl {
    let url: URL
    let picture = CALayer()
    let compactLabel = CATextLayer()
    let focusedLabel = CATextLayer()
    private let cropFace = CALayer()
    private let isTile: Bool
    private var sourcePixels: CGImage?
    // Orbit pictures rest at a small size. The full raster is held only while
    // this picture is selected, enlarged, or shrinking back into the orbit.
    private var detailPixels: CGImage?
    private var tileArtwork: TileArtwork?
    private var tileAngle: CGFloat = 0
    private var showsSource: Bool?
    private var sourceName: String?
    private var displayName = ""
    var angleOffset: Double
    var focusMotion = FocusSpring()
    var focus: CGFloat { focusMotion.value }
    private var needsFrontPass = false
    var canExchange: Bool { !targetsForeground && focus == 0 && !isScaling && !needsFrontPass }
    private var targetsForeground = false
    private var displayedDiameter: CGFloat = 0
    private var normalDiameterAtSelection: CGFloat?
    private var scaleFlight: (from: CGFloat, elapsed: TimeInterval)?
    var isScaling: Bool { scaleFlight != nil }
    var depth: CGFloat = 0
    var pictureRect: CGRect = .zero
    var labelRect: CGRect = .zero
    var aspectRatio: CGFloat = 1
    var tileCenter: CGPoint = .zero
    private var compactSize = CGSize.zero
    private(set) var focusedSize = CGSize.zero
    weak var orbit: OrbitView?

    init(url: URL, name: String, angle: Double, orbit: OrbitView) {
        isTile = orbit.motionStyle == .tiles
        self.url = url
        self.angleOffset = angle
        self.orbit = orbit
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp(orbit.nameForItem == nil ? "選択したファイルを開きます。" : "選択した項目を開きます。")
        focusRingType = .none

        picture.contentsGravity = .resizeAspect
        picture.minificationFilter = .trilinear
        picture.magnificationFilter = .linear
        picture.shadowColor = NSColor.black.cgColor
        picture.shadowOpacity = 0.36
        picture.shadowRadius = 5
        picture.shadowOffset = CGSize(width: 0, height: -2)
        layer?.addSublayer(picture)
        if isTile {
            // The intact crop can dissolve into the uncropped preview in flight.
            cropFace.name = "tileCrop"
            cropFace.contentsGravity = .resizeAspect
            cropFace.masksToBounds = true
            cropFace.zPosition = -1
            cropFace.isHidden = true
            layer?.addSublayer(cropFace)
        }

        for caption in [compactLabel, focusedLabel] {
            caption.alignmentMode = .center
            caption.shadowColor = NSColor.black.cgColor
            caption.shadowOpacity = 1
            caption.shadowRadius = 2.1
            caption.shadowOffset = CGSize(width: 0, height: -1)
            layer?.addSublayer(caption)
        }
        compactLabel.truncationMode = .none
        focusedLabel.isWrapped = true
        updateName(name)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func updateName(_ name: String) -> Bool {
        guard name != sourceName else { return false }
        sourceName = name
        displayName = String(name.map { $0.isNewline || $0 == "\t" ? " " : $0 })
        setAccessibilityLabel(name)
        updateNameVisibility()
        focusedLabel.string = Self.caption(displayName, size: 14, lineBreak: .byCharWrapping)
        return true
    }

    func updateNameVisibility() {
        let showsNames = orbit?.showsNames == true
        compactLabel.isHidden = !showsNames
        focusedLabel.isHidden = !showsNames
        toolTip = showsNames ? sourceName : nil
    }

    private static func caption(_ name: String, size: CGFloat, lineBreak: NSLineBreakMode) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = lineBreak
        return NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: NSColor.white,
            .strokeWidth: -2,
            .strokeColor: NSColor(white: 0.08, alpha: 0.9),
            .paragraphStyle: paragraph
        ])
    }

    // CATextLayer may vertically clip overlong attributed text even in single-line
    // truncation mode. Fit the actual grapheme clusters before giving it the line.
    private func compactCaption(fitting width: CGFloat) -> NSAttributedString {
        let full = Self.caption(displayName, size: 13, lineBreak: .byClipping)
        guard ceil(full.size().width) > width else { return full }
        let characters = Array(displayName)
        var low = 0
        var high = characters.count - 1
        var best = Self.caption("…", size: 13, lineBreak: .byClipping)
        while low <= high {
            let keep = (low + high) / 2
            let candidate = String(characters.prefix((keep + 1) / 2)) + "…" + String(characters.suffix(keep / 2))
            let line = Self.caption(candidate, size: 13, lineBreak: .byClipping)
            if ceil(line.size().width) <= width {
                best = line
                low = keep + 1
            } else {
                high = keep - 1
            }
        }
        return best
    }

    func prepareLabels(for layout: OrbitLayout, compactWidth: CGFloat, backingScale: CGFloat) {
        guard let focused = focusedLabel.string as? NSAttributedString else { return }
        let compact = compactCaption(fitting: compactWidth - 8)
        compactLabel.string = compact
        compactSize = CGSize(width: ceil(compact.size().width) + 8, height: 20)
        let fullWidth = min(layout.focusedLabelWidth, ceil(focused.size().width) + 6)
        let measured = focused.boundingRect(with: NSSize(width: fullWidth - 2, height: .greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin, .usesFontLeading])
        focusedSize = CGSize(width: fullWidth, height: ceil(measured.height) + 5)
        for layer in [picture, compactLabel, focusedLabel] { layer.contentsScale = backingScale }
    }

    static func raster(_ image: NSImage) -> CGImage? {
        var proposed = CGRect(x: 0, y: 0, width: 384, height: 384)
        // Quick Look supplies a higher-resolution raster for the enlarged file.
        let bitmap = image.representations.compactMap { $0 as? NSBitmapImageRep }.max {
            max($0.pixelsWide, $0.pixelsHigh) < max($1.pixelsWide, $1.pixelsHigh)
        }
        return bitmap?.cgImage ?? image.cgImage(forProposedRect: &proposed, context: nil, hints: nil)
    }

    /// A copy no larger than `maxEdge` pixels, in the source's own color space.
    static func downsampled(_ image: CGImage, maxEdge: CGFloat) -> CGImage {
        let longest = CGFloat(max(image.width, image.height))
        guard longest > maxEdge else { return image }
        let width = max(1, Int((CGFloat(image.width) * maxEdge / longest).rounded()))
        let height = max(1, Int((CGFloat(image.height) * maxEdge / longest).rounded()))
        return redrawn(image, width: width, height: height)
    }

    /// A pixel-for-pixel copy this view owns. Icon Services hands every caller
    /// the same shared raster, and Core Animation's copy of it lives as long as
    /// that raster does, so displaying the shared one would never free it.
    static func ownedCopy(_ image: CGImage) -> CGImage {
        redrawn(image, width: image.width, height: image.height)
    }

    private static func redrawn(_ image: CGImage, width: Int, height: Int) -> CGImage {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        // App icons arrive as half-float extended sRGB, which has no 8-bit
        // context. Keep the source's depth so colors are unchanged.
        let premultiplied = CGImageAlphaInfo.premultipliedLast.rawValue
        let formats: [(bits: Int, info: UInt32)] = image.bitsPerComponent > 8
            ? [(16, premultiplied | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)]
            : [(8, premultiplied | CGBitmapInfo.byteOrder32Big.rawValue),
               (16, premultiplied | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)]
        guard let context = formats.lazy.compactMap({
            CGContext(data: nil, width: width, height: height, bitsPerComponent: $0.bits,
                      bytesPerRow: 0, space: space, bitmapInfo: $0.info)
        }).first else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    func updateImage(_ pixels: CGImage, artwork: TileArtwork? = nil) {
        tileArtwork = artwork
        detailPixels = nil
        let original = artwork?.original ?? pixels
        aspectRatio = CGFloat(original.width) / CGFloat(max(1, original.height))
        sourcePixels = original
        cropFace.contents = artwork?.pixels
        showsSource = nil
        showSource(!isTile || focus > 0)
    }

    private func showSource(_ source: Bool) {
        guard showsSource != source else { return }
        picture.contents = source ? sourcePixels : tileArtwork?.pixels
        showsSource = source
    }

    /// Swap between the resting raster and the full one as the picture lifts and settles.
    private func updateDetail() {
        guard !isTile, showsSource == true else { return }
        let needsDetail = targetsForeground || focus > 0 || scaleFlight != nil
        if needsDetail, detailPixels == nil, let full = orbit?.detailPixels(for: url) {
            detailPixels = full
            picture.contents = full
        } else if !needsDetail, detailPixels != nil {
            detailPixels = nil
            picture.contents = sourcePixels
        }
    }

    func setForeground(_ selected: Bool) {
        if selected, normalDiameterAtSelection == nil {
            normalDiameterAtSelection = displayedDiameter
        }
        targetsForeground = selected
        needsFrontPass = !selected
        setAccessibilitySelected(selected)
        // Capture the visible size even if the previous flight was interrupted.
        scaleFlight = (displayedDiameter, 0)
    }

    func inheritSelection(from previous: OrbitFileControl) {
        focusMotion = previous.focusMotion
        displayedDiameter = previous.displayedDiameter
        normalDiameterAtSelection = previous.normalDiameterAtSelection
        scaleFlight = previous.scaleFlight
    }

    func passedFrontOfOrbit() {
        if !targetsForeground, focus == 0, !isScaling {
            needsFrontPass = false
        }
    }

    private func advanceDiameter(toward target: CGFloat, elapsed: TimeInterval) {
        guard var flight = scaleFlight else {
            displayedDiameter = target
            return
        }
        flight.elapsed += elapsed
        let t = focusSpringRate * flight.elapsed
        let remaining = (1 + t) * exp(-t)
        if remaining < 0.0001 {
            displayedDiameter = target
            scaleFlight = nil
            if !targetsForeground { normalDiameterAtSelection = nil }
        } else {
            displayedDiameter = interpolate(target, flight.from, remaining)
            scaleFlight = flight
        }
    }

    func place(in layout: OrbitLayout, point: CGPoint, normalDiameter: CGFloat, baseDepth: CGFloat,
               yaw: CGFloat, keepOnScreen: Bool, elapsed: TimeInterval, visibility: CGFloat) {
        // Keep the clicked diameter through an interrupted release/reselect.
        let showsNames = !focusedLabel.isHidden
        let placement = layout.focusPlacement(aspect: aspectRatio, captionHeight: showsNames ? focusedSize.height : 0,
                                             normal: normalDiameterAtSelection ?? normalDiameter)
        let finalDiameter = placement.diameter
        advanceDiameter(toward: targetsForeground ? finalDiameter : normalDiameter, elapsed: elapsed)
        let diameter = min(displayedDiameter, max(normalDiameter, finalDiameter))
        // Normal cells are true squares. The full source aspect is revealed
        // continuously as the selected crop lifts away from the moving wall.
        let fit = isTile ? focus : 1
        let width = diameter * interpolate(1, min(1, aspectRatio), fit)
        let height = diameter * interpolate(1, 1 / max(1, aspectRatio), fit)
        let moving = CGPoint(x: interpolate(point.x, layout.focusCenter.x, focus),
                             y: interpolate(point.y, layout.focusCenter.y, focus))
        // Resting orbit labels keep their edge clearance. As the picture lifts,
        // the full name takes its own fitted position, independent of the anchor.
        let pictureSize = CGSize(width: width, height: height)
        let orbitCenter = layout.fittedCenter(moving, picture: pictureSize, captionHeight: showsNames ? compactSize.height : 0)
        let center = keepOnScreen ? CGPoint(x: interpolate(orbitCenter.x, moving.x, focus),
                                             y: interpolate(orbitCenter.y, moving.y, focus)) : moving
        pictureRect = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        tileAngle = isTile ? TileLayout.angle * (1 - focus) : 0
        let cosA = cos(tileAngle), sinA = sin(tileAngle)
        let rotatedWidth = width * abs(cosA) + height * abs(sinA)
        let rotatedHeight = width * abs(sinA) + height * abs(cosA)
        let artworkBounds = CGRect(x: center.x - rotatedWidth / 2, y: center.y - rotatedHeight / 2,
                                   width: rotatedWidth, height: rotatedHeight)
        let top = artworkBounds.minY - 4
        let compactY = isTile ? pictureRect.minY + 4 : top - compactSize.height
        let compact = CGRect(x: center.x - compactSize.width / 2, y: compactY,
                             width: compactSize.width, height: compactSize.height)
        let safe = layout.focusBounds
        let expandedX = min(max(center.x - focusedSize.width / 2, safe.minX + 6), safe.maxX - focusedSize.width - 6)
        let desiredY = placement.nameAbove ? artworkBounds.maxY + 4 : top - focusedSize.height
        let expandedY = max(safe.minY + 6, min(desiredY, safe.maxY - focusedSize.height - 6))
        let expanded = CGRect(x: expandedX, y: expandedY, width: focusedSize.width, height: focusedSize.height)
        let captionMix = min(1, max(0, (focus - 0.25) / 0.50))
        if !showsNames || (isTile && tileArtwork == nil) {
            labelRect = .null
        } else {
            labelRect = focus > 0.5 ? expanded : compact
        }
        let outer = artworkBounds.union(labelRect)
        frame = outer

        picture.bounds = CGRect(origin: .zero, size: pictureRect.size)
        picture.position = CGPoint(x: center.x - outer.minX, y: center.y - outer.minY)
        var turn = CATransform3DIdentity
        turn.m34 = -1.0 / 950
        turn = CATransform3DRotate(turn, yaw * (1 - focus), 0, 1, 0)
        picture.transform = isTile ? CATransform3DMakeRotation(tileAngle, 0, 0, 1) : turn
        compactLabel.frame = compact.offsetBy(dx: -outer.minX, dy: -outer.minY)
        focusedLabel.frame = expanded.offsetBy(dx: -outer.minX, dy: -outer.minY)

        // Crossfade to an unabridged filename in the foreground.
        compactLabel.opacity = isTile && tileArtwork == nil ? 0 : Float(1 - captionMix)
        focusedLabel.opacity = isTile && tileArtwork == nil ? 0 : Float(captionMix)
        if isTile {
            let reveal = min(1, focus / 0.78)
            showSource(focus > 0)
            picture.opacity = focus == 0 ? 1 : Float(reveal)
            picture.shadowOpacity = Float(0.54 * focus)
            cropFace.isHidden = focus == 0 || reveal == 1
            cropFace.bounds = picture.bounds
            cropFace.position = picture.position
            cropFace.transform = picture.transform
            cropFace.opacity = Float(1 - reveal)
        }
        updateDetail()
        depth = baseDepth + 2 * focus + (targetsForeground ? 4 : 0)
        layer?.zPosition = depth
        layer?.opacity = Float(visibility * interpolate(0.77 + 0.23 * baseDepth, 1, focus))
    }

    func containsPreview(at point: CGPoint) -> Bool {
        guard (layer?.opacity ?? 0) > 0.12 else { return false }
        if isTile {
            guard let artwork = tileArtwork else { return false }
            if labelRect.contains(point) { return true }
            guard frame.contains(point) else { return false }
            // WindowServer and the input panel must agree on the clear corners,
            // inter-icon gutter, and transparent holes in the native artwork.
            let dx = point.x - pictureRect.midX, dy = point.y - pictureRect.midY
            let cosA = cos(tileAngle), sinA = sin(tileAngle)
            let x = dx * cosA + dy * sinA, y = dy * cosA - dx * sinA
            func opacity(_ map: TileArtwork.AlphaMap, aspect: CGFloat) -> CGFloat {
                let width = min(pictureRect.width, pictureRect.height * aspect)
                let height = width / aspect
                guard width > 0, height > 0 else { return 0 }
                return map.opacity(x: x / width + 0.5, y: y / height + 0.5)
            }
            if focus == 0 { return opacity(artwork.alpha, aspect: 1) >= 0.05 }
            let reveal = min(1, focus / 0.78)
            let front = reveal * opacity(artwork.originalAlpha, aspect: aspectRatio)
            let back = (1 - reveal) * opacity(artwork.alpha, aspect: 1)
            return front + back * (1 - front) >= 0.05
        }
        return pictureRect.insetBy(dx: -4, dy: -4).contains(point) ||
        labelRect.insetBy(dx: -3, dy: -3).contains(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        orbit?.handleMouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        orbit?.rightMouseDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let orbit else { return false }
        orbit.selectControl(self)
        orbit.onOpen?(url)
        return true
    }
}

final class OrbitView: NSView {
    var onOpen: ((URL) -> Void)?
    var onContextMenu: ((URL, NSPoint) -> Void)?
    var onSelectionChange: ((URL?) -> Void)?
    var onVisibleItemsChange: (([URL]) -> Void)?
    var showsNames = true {
        didSet {
            guard oldValue != showsNames else { return }
            for case let control as OrbitFileControl in subviews { control.updateNameVisibility() }
            advanceMotion(by: 0)
        }
    }
    var nameForItem: ((URL) -> String?)? {
        didSet { refreshVisibleNames() }
    }
    private(set) var visibleItems: [URL] = []
    private(set) var selectedItem: URL?
    private var urls: [URL] = []
    private var controls: [URL: OrbitFileControl] = [:]
    private(set) var motionStyle = MotionStyle.orbit
    private var tileLayout = TileLayout(.zero)
    private var tilesReversed = false
    private var tilesStaggered = false

    func configureTiles(reversed: Bool, staggered: Bool) {
        guard tilesReversed != reversed || tilesStaggered != staggered else { return }
        tilesReversed = reversed
        tilesStaggered = staggered
        if motionStyle == .tiles { advanceMotion(by: 0) }
    }

    private var tileTime: TimeInterval = 0
    private var tileControls: [Int: OrbitFileControl] = [:]
    // Controls in flight can outlive the lattice cell that they came from.
    private var departingTiles: [OrbitFileControl] = []
    private var tileUnderlays: [Int: (view: OrbitFileControl, opacity: CGFloat)] = [:]
    // Only a lifted cell needs a second copy. Its square keeps moving at the
    // original lattice position while its interactive occurrence is in front.
    private var tileBackings: [Int: OrbitFileControl] = [:]
    private var squareArt: [URL: TileArtwork] = [:]
    private var accessibleTileIDs: [ObjectIdentifier] = []
    private var cachedPixels: [URL: CGImage] = [:]
    // Orbit mode keeps only resting-size rasters in cachedPixels. The source
    // image renders the full raster again when a picture is selected.
    private var sourceImages: [URL: NSImage] = [:]
    private weak var pinnedControl: OrbitFileControl?
    private var activeControls: [OrbitFileControl] {
        motionStyle == .orbit ? Array(controls.values) : Array(tileControls.values) + departingTiles
    }
    private var compactWidth: CGFloat {
        motionStyle == .orbit ? layout.compactLabelWidth : tileLayout.compactLabelWidth
    }
    private var urlIndices: [URL: Int] = [:]
    private var nextIndex = 0
    private var layout = OrbitLayout(.zero)
    private var densityMotion = FocusSpring()
    private var angularSpeed = fullTurn / uncrowdedOrbitPeriod
    private var orbitLift = FocusSpring()
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var phase: Double = -0.24
    private var isPaused = false
    private var firstClick: (url: URL, point: CGPoint, time: TimeInterval)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layout = OrbitLayout(bounds)
        tileLayout = TileLayout(bounds)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("デスクトップのファイル")
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        let oldSize = bounds.size
        super.setFrameSize(newSize)
        guard oldSize != newSize else { return }
        layout = OrbitLayout(bounds)
        refreshFocusRegion()
        tileLayout = TileLayout(bounds)
        layout.targetDensity = layout.targetDensity(for: urls.count)
        densityMotion = FocusSpring(layout.targetDensity)
        layout.density = densityMotion.value
        reconcileVisibleItems()
        prepareLabels()
        advanceMotion(by: 0)
    }

    @discardableResult
    private func refreshFocusRegion() -> Bool {
        var safe = bounds
        var center = CGPoint(x: bounds.midX, y: bounds.midY)
        if let window, let screen = window.screen {
            let visible = convert(window.convertFromScreen(screen.visibleFrame), from: nil)
            let viewport = bounds.insetBy(dx: -1, dy: -1)
            if !visible.isEmpty, viewport.contains(visible) {
                // An orbit panel covers visibleFrame; a tile panel spans frame.
                // The geometric display midpoint is identical in screen space.
                let screenCenter = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
                let local = convert(window.convertPoint(fromScreen: screenCenter), from: nil)
                let available = bounds.intersection(visible)
                if available.contains(local) {
                    safe = available
                    center = local
                }
            }
        }
        guard layout.focusCenter != center || layout.focusBounds != safe else { return false }
        layout.focusCenter = center
        layout.focusBounds = safe
        return true
    }

    @objc private func desktopGeometryChanged(_ notification: Notification) {
        if refreshFocusRegion() {
            prepareLabels()
            advanceMotion(by: 0)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refreshFocusRegion()
        prepareLabels()
        advanceMotion(by: 0)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        lastTimestamp = nil
        let notifications = NotificationCenter.default
        let geometryEvents = [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification,
                              NSApplication.didChangeScreenParametersNotification]
        for name in geometryEvents { notifications.removeObserver(self, name: name, object: nil) }
        refreshFocusRegion()
        guard let window else { return }
        for name in geometryEvents {
            let sender: Any? = name == NSApplication.didChangeScreenParametersNotification ? nil : window
            notifications.addObserver(self, selector: #selector(desktopGeometryChanged(_:)), name: name, object: sender)
        }
        prepareLabels()
        let driver = displayLink(target: self, selector: #selector(tick(_:)))
        driver.add(to: .main, forMode: .common)
        link = driver
        advanceMotion(by: 0)
    }

    /// Both styles display the same source. A style change retains the item
    /// selection and decoded images, while discarding the old geometry.
    func setMotionStyle(_ style: MotionStyle) {
        guard style != motionStyle else { return }
        let held = pinnedControl
        firstClick = nil
        pinnedControl = nil
        selectedItem = nil
        discardControls()
        motionStyle = style
        tileTime = 0
        lastTimestamp = nil
        reconcileVisibleItems()
        if let held {
            selectItem(held.url)
            pinnedControl?.inheritSelection(from: held)
            advanceMotion(by: 0)
        }
        wake()
    }

    private func discardControls() {
        for view in subviews { view.removeFromSuperview() }
        controls.removeAll()
        tileControls.removeAll()
        departingTiles.removeAll()
        tileUnderlays.removeAll()
        tileBackings.removeAll()
        squareArt.removeAll()
        accessibleTileIDs.removeAll()
        visibleItems.removeAll()
        setAccessibilityChildren([])
    }

    private func name(for url: URL) -> String {
        if let provided = nameForItem?(url), !provided.isEmpty { return provided }
        return url.isFileURL ? url.lastPathComponent : "項目"
    }

    private func refreshVisibleNames() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        var changed = false
        for control in activeControls + Array(tileBackings.values) where control.updateName(name(for: control.url)) {
            control.prepareLabels(for: layout, compactWidth: compactWidth, backingScale: scale)
            changed = true
        }
        if changed { advanceMotion(by: 0) }
    }

    func setItems(_ incoming: [URL]) {
        if incoming.isEmpty {
            // A mode switch may reuse a URL with a different name, image and action.
            urls.removeAll()
            urlIndices.removeAll()
            nextIndex = 0
            firstClick = nil
            clearSelection()
            let hadSlots = !visibleItems.isEmpty
            discardControls()
            cachedPixels.removeAll()
            sourceImages.removeAll()
            tileTime = 0
            phase = -0.24
            angularSpeed = fullTurn / uncrowdedOrbitPeriod
            densityMotion = FocusSpring()
            layout.targetDensity = 0
            layout.density = 0
            orbitLift = FocusSpring()
            lastTimestamp = nil
            wake()
            if hadSlots { onVisibleItemsChange?([]) }
            return
        }
        // A Dock window title can change while its AX identity stays the same.
        if nameForItem != nil { refreshVisibleNames() }
        guard incoming != urls else { return }
        var indices: [URL: Int] = [:]
        var items: [URL] = []
        for url in incoming where indices[url] == nil {
            indices[url] = items.count
            items.append(url)
        }
        guard items != urls else { return }
        // Preserve the queue cursor across insertions, deletions and re-sorts. If
        // its file was deleted, continue at the next surviving file in the old order.
        var continuation = 0
        for step in urls.indices {
            if let index = indices[urls[(nextIndex + step) % urls.count]] {
                continuation = index
                break
            }
        }
        let density = layout.targetDensity(for: items.count)
        if layout.targetDensity != density {
            layout.targetDensity = density
            prepareLabels()
        }
        if urls.isEmpty {
            densityMotion = FocusSpring(density)
            layout.density = density
        }
        urls = items
        urlIndices = indices
        nextIndex = continuation
        if let selectedItem, indices[selectedItem] == nil { clearSelection() }
        reconcileVisibleItems()
    }

    private func nextUndisplayed(excluding occupied: Set<URL>) -> URL? {
        guard occupied.count < urls.count else { return nil }
        // A free URL must occur within one more step than there are occupied slots.
        for _ in 0...occupied.count {
            let candidate = urls[nextIndex]
            nextIndex = (nextIndex + 1) % urls.count
            if !occupied.contains(candidate) { return candidate }
        }
        return nil
    }

    private func reconcileVisibleItems() {
        if motionStyle == .tiles {
            advanceMotion(by: 0)
            wake()
            return
        }
        let capacity = min(urls.count, layout.capacity)
        var slots: [URL?] = visibleItems.map { urlIndices[$0] == nil ? nil : $0 }
        while slots.count > capacity {
            if let empty = slots.firstIndex(of: nil) {
                slots.remove(at: empty)
            } else {
                // Retain the selected file and the previews nearest the user.
                let removable = slots.indices.filter { slots[$0] != selectedItem }
                guard let rear = removable.min(by: {
                    (slots[$0].flatMap { controls[$0]?.depth } ?? 0) <
                    (slots[$1].flatMap { controls[$0]?.depth } ?? 0)
                }) else { break }
                slots.remove(at: rear)
            }
        }
        if slots.count < capacity { slots += Array(repeating: nil, count: capacity - slots.count) }
        var occupied = Set(slots.compactMap { $0 })
        for i in slots.indices where slots[i] == nil {
            guard let next = nextUndisplayed(excluding: occupied) else { continue }
            slots[i] = next
            occupied.insert(next)
        }
        // When everything fits, existing controls glide into the provider's
        // current order, including after the user rearranges their Dock.
        let ordered = capacity == urls.count ? urls : slots.compactMap { $0 }
        guard installSlots(ordered) else { return }
        advanceMotion(by: 0)
        wake()
        onVisibleItemsChange?(visibleItems)
    }

    @discardableResult
    private func installSlots(_ items: [URL]) -> Bool {
        guard items != visibleItems else { return false }
        let oldAngles = visibleItems.map { controls[$0]?.angleOffset }
        visibleItems = items
        if let selectedItem, !items.contains(selectedItem) { clearSelection() }
        if let firstClick, !items.contains(firstClick.url) { self.firstClick = nil }
        for url in controls.keys where !items.contains(url) {
            controls.removeValue(forKey: url)?.removeFromSuperview()
        }
        for (i, url) in items.enumerated() where controls[url] == nil {
            let ideal = fullTurn * Double(i) / Double(items.count)
            let angle = i < oldAngles.count ? oldAngles[i] ?? ideal : ideal
            controls[url] = makeControl(for: url, angle: angle)
        }
        cachedPixels = cachedPixels.filter { items.contains($0.key) }
        sourceImages = sourceImages.filter { items.contains($0.key) }
        setAccessibilityChildren(items.compactMap { controls[$0] })
        return true
    }

    private func makeControl(for url: URL, angle: Double = 0) -> OrbitFileControl {
        let view = OrbitFileControl(url: url, name: name(for: url), angle: angle, orbit: self)
        addSubview(view)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        view.prepareLabels(for: layout, compactWidth: compactWidth, backingScale: scale)
        if cachedPixels[url] == nil, motionStyle == .orbit, onVisibleItemsChange == nil, url.isFileURL {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            sourceImages[url] = icon
            cachedPixels[url] = OrbitFileControl.raster(icon).map(restingPixels)
        }
        if let pixels = cachedPixels[url] {
            if motionStyle == .tiles, squareArt[url] == nil { squareArt[url] = TileArtwork.make(from: pixels) }
            view.updateImage(pixels, artwork: squareArt[url])
        }
        return view
    }

    /// Small enough to save memory, with margin above the largest resting size.
    /// Uses the densest attached display so a later display change stays sharp.
    private func restingPixels(_ full: CGImage) -> CGImage {
        let scale = max(window?.backingScaleFactor ?? 1, NSScreen.screens.map(\.backingScaleFactor).max() ?? 2)
        return OrbitFileControl.downsampled(full, maxEdge: ceil(largestRestingOrbitSide * scale * 1.25))
    }

    /// The full raster for a selected picture, released once it settles again.
    fileprivate func detailPixels(for url: URL) -> CGImage? {
        guard let image = sourceImages[url], let full = OrbitFileControl.raster(image) else { return nil }
        let isBitmap = image.representations.contains { $0 is NSBitmapImageRep }
        return isBitmap ? full : OrbitFileControl.ownedCopy(full)
    }

    private func prepareLabels() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        for control in activeControls + Array(tileBackings.values) { control.prepareLabels(for: layout, compactWidth: compactWidth, backingScale: scale) }
    }

    func updatePreview(_ image: NSImage, for url: URL) {
        guard visibleItems.contains(url), let full = OrbitFileControl.raster(image) else { return }
        let pixels: CGImage
        if motionStyle == .orbit {
            sourceImages[url] = image
            pixels = restingPixels(full)
        } else {
            pixels = full
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if motionStyle == .tiles, cachedPixels[url] !== pixels || squareArt[url] == nil {
            squareArt[url] = TileArtwork.make(from: pixels)
        }
        cachedPixels[url] = pixels
        let matching = activeControls + Array(tileBackings.values) + tileUnderlays.values.map(\.view)
        for control in matching where control.url == url {
            control.updateImage(pixels, artwork: squareArt[url])
            // Resting wall cells always have the same square geometry. A stream
            // of new images can refresh them without laying out the whole wall.
            if motionStyle == .tiles, control.focus > 0 { placeTile(control, elapsed: 0, opacity: 1) }
        }
        if motionStyle == .orbit { advanceMotion(by: 0) }
        CATransaction.commit()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        wake()
    }

    private func wake() {
        if link?.isPaused == true { lastTimestamp = nil }
        link?.isPaused = urls.isEmpty
    }

    @objc private func tick(_ sender: CADisplayLink) {
        let now = sender.targetTimestamp
        let elapsed = lastTimestamp.map { min(0.1, max(0, now - $0)) } ?? 0
        lastTimestamp = now
        advanceMotion(by: elapsed)
    }

    func advanceMotion(by elapsed: TimeInterval) {
        if motionStyle == .tiles {
            advanceTiles(by: elapsed)
            return
        }
        guard !controls.isEmpty else {
            link?.isPaused = true
            return
        }
        let previousPhase = phase
        let overflow = urls.count > visibleItems.count
        if !isPaused {
            let desiredSpeed = fullTurn / layout.period(for: urls.count)
            let decay = exp(-1.5 * elapsed)
            phase += desiredSpeed * elapsed + (angularSpeed - desiredSpeed) * (1 - decay) / 1.5
            angularSpeed = desiredSpeed + (angularSpeed - desiredSpeed) * decay
        }

        var replacements: [Int] = []
        let decay = exp(-focusSpringRate * elapsed)
        // A→B keeps the scene open while A travels back to its live moving slot.
        var settling = orbitLift.advance(toward: selectedItem == nil ? 0 : 1, elapsed: elapsed, decay: decay)
        if densityMotion.advance(toward: layout.targetDensity, elapsed: elapsed, decay: decay) {
            settling = true
        }
        layout.density = densityMotion.value
        for (i, url) in visibleItems.enumerated() {
            guard let item = controls[url] else { continue }
            let previousAngle = previousPhase + item.angleOffset
            let desiredAngle = fullTurn * Double(i) / Double(visibleItems.count)
            let delta = atan2(sin(desiredAngle - item.angleOffset), cos(desiredAngle - item.angleOffset))
            if abs(delta) < 0.0002 {
                item.angleOffset += delta
            } else {
                item.angleOffset += delta * (1 - exp(-6 * elapsed))
                settling = true
            }

            let angle = phase + item.angleOffset
            if elapsed > 0, !isPaused {
                if floor(angle / fullTurn) > floor(previousAngle / fullTurn) {
                    // A released file gets a visible pass through the front before
                    // it can again fade out to make space for another desktop file.
                    item.passedFrontOfOrbit()
                }
                if overflow, item.canExchange, floor((angle - .pi) / fullTurn) > floor((previousAngle - .pi) / fullTurn) {
                    replacements.append(i)
                }
            }
            if item.focusMotion.advance(toward: url == selectedItem ? 1 : 0, elapsed: elapsed, decay: decay) {
                settling = true
            }
        }

        // Exchange identities only at the far-side crossing, where this slot
        // is transparent. Retained controls keep their transforms and thumbnails.
        var changed = false
        if !replacements.isEmpty {
            var next = visibleItems
            var occupied = Set(visibleItems)
            for i in replacements {
                guard let incoming = nextUndisplayed(excluding: occupied) else { continue }
                occupied.remove(next[i])
                occupied.insert(incoming)
                next[i] = incoming
            }
            changed = installSlots(next)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for item in controls.values {
            var visibility: CGFloat = 1
            if overflow, item.canExchange {
                let fromBack = (phase + item.angleOffset - .pi).remainder(dividingBy: fullTurn)
                let fade = min(1, abs(fromBack) / (angularSpeed * 0.38))
                visibility = fade * fade * (3 - 2 * fade)
            }
            let angle = phase + item.angleOffset
            let position = layout.orbit(at: angle, lift: orbitLift.value)
            item.place(in: layout, point: position.point, normalDiameter: layout.side * (0.64 + 0.36 * position.depth),
                       baseDepth: position.depth, yaw: 0.13 * sin(angle), keepOnScreen: true,
                       elapsed: elapsed, visibility: visibility)
            if item.isScaling { settling = true }
        }
        CATransaction.commit()
        if isPaused && !settling { link?.isPaused = true }
        if changed { onVisibleItemsChange?(visibleItems) }
    }

    private func nearestTile(for url: URL) -> OrbitFileControl? {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        return tileControls.values.filter { $0.url == url }.min {
            hypot($0.tileCenter.x - center.x, $0.tileCenter.y - center.y) <
            hypot($1.tileCenter.x - center.x, $1.tileCenter.y - center.y)
        }
    }

    private func returnSlot(for url: URL, avoiding next: OrbitFileControl?) -> Int? {
        let safe = bounds.insetBy(dx: tileLayout.side / 2, dy: tileLayout.side / 2 + 22)
        let eligible = tileControls.filter { $0.value !== pinnedControl && $0.value !== next }
        // Follow the row backwards from the center. A unique returning item
        // rejoins on the visible, upper-left part of its path across the display.
        let reference = CGPoint(x: bounds.midX, y: bounds.midY)
        let speed = tileLayout.velocity
        let velocity = tilesReversed ? CGVector(dx: -speed.dx, dy: -speed.dy) : speed
        let entryTime = min(max(0, bounds.width / 2 - tileLayout.side) / max(1, abs(velocity.dx)),
                            max(0, bounds.height / 2 - tileLayout.side) / max(1, abs(velocity.dy)))
        let entry = CGPoint(x: reference.x - velocity.dx * entryTime, y: reference.y - velocity.dy * entryTime)
        return eligible.min { a, b in
            func rank(_ tile: OrbitFileControl) -> (Int, CGFloat) {
                let point = tile.tileCenter
                if tile.url == url, safe.contains(point) {
                    return (0, hypot(point.x - reference.x, point.y - reference.y))
                }
                return (tile.isScaling ? 2 : 1, hypot(point.x - entry.x, point.y - entry.y))
            }
            return rank(a.value) < rank(b.value)
        }?.key
    }

    private func replaceTile(at id: Int, with new: OrbitFileControl, blend: Bool = false) {
        guard let old = tileControls[id], old !== new else { return }
        new.tileCenter = old.tileCenter
        tileUnderlays.removeValue(forKey: id)?.view.removeFromSuperview()
        tileBackings.removeValue(forKey: id)?.removeFromSuperview()
        if blend && bounds.intersects(old.frame) {
            old.setAccessibilityElement(false)
            tileUnderlays[id] = (old, 1)
        } else {
            old.removeFromSuperview()
        }
        tileControls[id] = new
    }

    private func placeTile(_ control: OrbitFileControl, elapsed: TimeInterval, opacity: CGFloat) {
        control.place(in: layout, point: control.tileCenter, normalDiameter: tileLayout.iconSide, baseDepth: 1,
                      yaw: 0, keepOnScreen: false, elapsed: elapsed, visibility: opacity)
    }

    private func advanceTiles(by elapsed: TimeInterval) {
        let travel = isPaused ? 0 : (tilesReversed ? -elapsed : elapsed)
        tileTime += travel
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let cells = tileLayout.cells(at: tileTime, itemCount: urls.count, backingScale: scale, staggered: tilesStaggered)
        let live = Set(cells.map(\.id))
        for (id, view) in tileControls where !live.contains(id) || urlIndices[view.url] == nil {
            tileControls.removeValue(forKey: id)
            tileBackings.removeValue(forKey: id)?.removeFromSuperview()
            tileUnderlays.removeValue(forKey: id)?.view.removeFromSuperview()
            if urlIndices[view.url] != nil && (view === pinnedControl || view.focus > 0 || view.isScaling) {
                departingTiles.append(view)
            } else {
                view.removeFromSuperview()
            }
        }

        var ordered: [OrbitFileControl] = []
        for cell in cells {
            let tile: OrbitFileControl
            if let current = tileControls[cell.id] {
                tile = current
            } else {
                tile = makeControl(for: urls[cell.itemIndex])
                tileControls[cell.id] = tile
            }
            tile.tileCenter = cell.center
            ordered.append(tile)
        }

        // The sheet continues under a held selection. A retiring occurrence
        // follows exactly the same velocity until its own silhouette is outside.
        for tile in departingTiles {
            if urlIndices[tile.url] == nil || (tile !== pinnedControl && tile.focus == 0 &&
                !tile.isScaling && !bounds.intersects(tile.frame)) {
                tile.removeFromSuperview()
            } else {
                tile.tileCenter.x += tileLayout.velocity.dx * travel
                tile.tileCenter.y += tileLayout.velocity.dy * travel
                ordered.append(tile)
            }
        }
        departingTiles.removeAll { $0.superview == nil }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let decay = exp(-focusSpringRate * elapsed)
        var settling = false
        for view in ordered {
            if view.focusMotion.advance(toward: view === pinnedControl ? 1 : 0, elapsed: elapsed, decay: decay) {
                settling = true
            }
            placeTile(view, elapsed: elapsed, opacity: 1)
            if view.isScaling { settling = true }
        }
        for (id, tile) in tileControls {
            guard tile.focus > 0 || tile.isScaling else {
                tileBackings.removeValue(forKey: id)?.removeFromSuperview()
                continue
            }
            let backing: OrbitFileControl
            if let existing = tileBackings[id], existing.url == tile.url {
                backing = existing
            } else {
                tileBackings.removeValue(forKey: id)?.removeFromSuperview()
                backing = makeControl(for: tile.url)
                backing.setAccessibilityElement(false)
                tileBackings[id] = backing
            }
            backing.tileCenter = tile.tileCenter
            placeTile(backing, elapsed: 0, opacity: 1)
            backing.layer?.zPosition = -2
        }
        // When a long-held pin joins an occupied cell, let its original content
        // fade as the returning picture settles. A normal sheet never swaps a
        // visible cell's URL as it moves.
        for (id, var underlay) in tileUnderlays {
            underlay.opacity = max(0, underlay.opacity - elapsed / 0.65)
            if underlay.opacity == 0 || tileControls[id] == nil {
                underlay.view.removeFromSuperview()
                tileUnderlays.removeValue(forKey: id)
            } else if let tile = tileControls[id] {
                underlay.view.tileCenter = tile.tileCenter
                placeTile(underlay.view, elapsed: elapsed, opacity: underlay.opacity)
                underlay.view.layer?.zPosition = 0
                tileUnderlays[id] = underlay
                settling = true
            }
        }
        CATransaction.commit()

        let accessible = ordered.filter { bounds.intersects($0.frame) }
        let ids = accessible.map(ObjectIdentifier.init)
        if ids != accessibleTileIDs {
            accessibleTileIDs = ids
            setAccessibilityChildren(accessible)
        }
        // The data provider sees unique URLs, even when many cells show the
        // same file. Raster data stays shared until the last occurrence leaves.
        let wanted = Set(ordered.map(\.url))
        if wanted != Set(visibleItems) {
            visibleItems = wanted.sorted { (urlIndices[$0] ?? 0) < (urlIndices[$1] ?? 0) }
            cachedPixels = cachedPixels.filter { wanted.contains($0.key) }
            sourceImages = sourceImages.filter { wanted.contains($0.key) }
            squareArt = squareArt.filter { wanted.contains($0.key) }
            onVisibleItemsChange?(visibleItems)
        }
        if urls.isEmpty || (isPaused && !settling) { link?.isPaused = true }
    }

    func selectItem(_ url: URL) {
        guard urlIndices[url] != nil, selectedItem != url else { return }
        if motionStyle == .tiles {
            if let control = nearestTile(for: url) {
                selectControl(control)
            } else if let slot = returnSlot(for: url, avoiding: nil) {
                let incoming = makeControl(for: url)
                replaceTile(at: slot, with: incoming, blend: true)
                advanceTiles(by: 0)
                selectControl(incoming)
            }
            return
        }
        var changed = false
        if controls[url] == nil {
            let candidates = visibleItems.indices.filter { visibleItems[$0] != selectedItem }
            guard let rear = candidates.min(by: {
                (controls[visibleItems[$0]]?.depth ?? 0) < (controls[visibleItems[$1]]?.depth ?? 0)
            }) else { return }
            var next = visibleItems
            next[rear] = url
            changed = installSlots(next)
            advanceMotion(by: 0)
        }
        if let control = controls[url] { selectControl(control) }
        if changed { onVisibleItemsChange?(visibleItems) }
    }

    fileprivate func selectControl(_ control: OrbitFileControl) {
        guard pinnedControl !== control else { return }
        firstClick = nil
        releasePin(avoiding: control)
        pinnedControl = control
        selectedItem = control.url
        control.setForeground(true)
        wake()
        onSelectionChange?(control.url)
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
    }

    func clearSelection() {
        firstClick = nil
        guard selectedItem != nil else { return }
        releasePin(avoiding: nil)
        pinnedControl = nil
        selectedItem = nil
        wake()
        onSelectionChange?(nil)
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
    }

    private func releasePin(avoiding next: OrbitFileControl?) {
        guard let old = pinnedControl else { return }
        if motionStyle == .tiles, urlIndices[old.url] != nil, old.focus >= 0.9999,
           !bounds.insetBy(dx: tileLayout.side, dy: tileLayout.side).contains(old.tileCenter),
           let slot = returnSlot(for: old.url, avoiding: next) {
            // Rejoin the flow on screen even after holding a selection for hours.
            // Transfer only a fully lifted control; its rendered center is fixed.
            if let oldID = tileControls.first(where: { $0.value === old })?.key {
                tileControls.removeValue(forKey: oldID)
                tileBackings.removeValue(forKey: oldID)?.removeFromSuperview()
            }
            departingTiles.removeAll { $0 === old }
            replaceTile(at: slot, with: old, blend: true)
        }
        old.setForeground(false)
    }

    private func control(at point: CGPoint) -> OrbitFileControl? {
        if let front = activeControls.filter({ $0.containsPreview(at: point) }).max(by: { $0.depth < $1.depth }) {
            return front
        }
        if let backing = tileBackings.first(where: { $0.value.containsPreview(at: point) }) {
            return tileControls[backing.key]
        }
        return nil
    }

    private func recentTarget(at point: CGPoint) -> URL? {
        guard let click = firstClick, selectedItem == click.url,
              ProcessInfo.processInfo.systemUptime - click.time <= NSEvent.doubleClickInterval,
              hypot(point.x - click.point.x, point.y - click.point.y) <= 6 else { return nil }
        return click.url
    }

    func containsPreview(at point: NSPoint) -> Bool {
        bounds.contains(point) && (recentTarget(at: point) != nil || control(at: point) != nil)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if recentTarget(at: local) != nil { return pinnedControl }
        return control(at: local) ?? (motionStyle == .tiles ? nil : self)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        handleMouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        showFileMenu(at: convert(event.locationInWindow, from: nil))
    }

    @discardableResult
    func showFileMenu(at point: NSPoint) -> Bool {
        firstClick = nil
        guard bounds.contains(point), let hit = control(at: point), let onContextMenu else { return false }
        window?.makeFirstResponder(self)
        selectControl(hit)
        onContextMenu(hit.url, point)
        return true
    }

    // A transparent NSWindow may pass the second mouse-down through to Finder
    // after the selected preview has left the first click's screen position.
    @discardableResult
    func completeDoubleClick(at point: NSPoint) -> Bool {
        guard let url = recentTarget(at: point) else { return false }
        firstClick = nil
        onOpen?(url)
        return true
    }

    fileprivate func handleMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.control) {
            showFileMenu(at: point)
            return
        }
        handleMouseDown(at: point, clickCount: event.clickCount, external: false)
    }

    @discardableResult
    func handleExternalMouseDown(at point: NSPoint) -> Bool {
        guard bounds.contains(point) else { return false }
        return handleMouseDown(at: point, clickCount: 1, external: true)
    }

    @discardableResult
    private func handleMouseDown(at point: NSPoint, clickCount: Int, external: Bool) -> Bool {
        if completeDoubleClick(at: point) { return true }
        guard let hit = control(at: point) else {
            clearSelection()
            return false
        }
        if clickCount == 2, firstClick?.url == hit.url, hit === pinnedControl {
            firstClick = nil
            onOpen?(hit.url)
            return true
        }
        // Finder received the external event, so AppKit has not given our
        // nonactivating panel keyboard focus. Request it only on a preview hit.
        if external { window?.makeKey() }
        window?.makeFirstResponder(self)
        selectControl(hit)
        firstClick = (hit.url, point, ProcessInfo.processInfo.systemUptime)
        return true
    }

    override func keyDown(with event: NSEvent) {
        let code = event.keyCode
        switch code {
        case 123, 126, 124, 125, 48:
            let backward = code == 123 || code == 126 || (code == 48 && event.modifierFlags.contains(.shift))
            guard !urls.isEmpty else { return }
            let firstVisible = visibleItems.first.flatMap { urlIndices[$0] } ?? 0
            let start = selectedItem.flatMap { urlIndices[$0] } ?? (firstVisible + (backward ? 1 : -1))
            selectItem(urls[(start + (backward ? -1 : 1) + urls.count) % urls.count])
        case 36, 76:
            if let selectedItem { onOpen?(selectedItem) }
        case 53: clearSelection()
        default: super.keyDown(with: event)
        }
    }
}
