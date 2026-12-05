import CoreGraphics
import Foundation

/// The compact square and the uncropped foreground share their source's real
/// color and alpha. Only transparent outer padding is removed from an icon.
struct TileArtwork {
    struct AlphaMap {
        private let bytes: [UInt8]
        let width: Int
        let height: Int

        init(_ image: CGImage) {
            let factor = min(1, 320 / CGFloat(max(image.width, image.height)))
            width = max(1, Int((CGFloat(image.width) * factor).rounded()))
            height = max(1, Int((CGFloat(image.height) * factor).rounded()))
            switch image.alphaInfo {
            case .none, .noneSkipFirst, .noneSkipLast:
                bytes = []
            default:
                let width = self.width, height = self.height
                var data = [UInt8](repeating: 0, count: width * height * 4)
                data.withUnsafeMutableBytes { bytes in
                    guard let bitmap = CGContext(data: bytes.baseAddress, width: width, height: height,
                                                 bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
                    bitmap.interpolationQuality = .medium
                    bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                }
                bytes = stride(from: 3, to: data.count, by: 4).map { data[$0] }
            }
        }

        var isOpaque: Bool { bytes.allSatisfy { $0 == 255 } }

        /// Input coordinates are normalized and measured from the bottom left.
        func opacity(x: CGFloat, y: CGFloat) -> CGFloat {
            guard x >= 0, y >= 0, x < 1, y < 1 else { return 0 }
            guard !bytes.isEmpty else { return 1 }
            let col = min(width - 1, Int(x * CGFloat(width)))
            let row = min(height - 1, Int((1 - y) * CGFloat(height)))
            return CGFloat(bytes[row * width + col]) / 255
        }

        func contentBounds(in image: CGImage) -> CGRect {
            let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            guard !bytes.isEmpty else { return full }
            struct Extent {
                var left = Int.max, top = Int.max, right = -1, bottom = -1
                var count = 0

                mutating func include(_ col: Int, _ row: Int) {
                    left = min(left, col)
                    right = max(right, col)
                    top = min(top, row)
                    bottom = max(bottom, row)
                    count += 1
                }

                var rect: CGRect {
                    CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
                }
            }
            var silhouette = Extent(), body = Extent()
            for row in 0..<height {
                for col in 0..<width {
                    let opacity = bytes[row * width + col]
                    if opacity > 7 { silhouette.include(col, row) }
                    if opacity > 64 { body.include(col, row) }
                }
            }
            guard silhouette.count > 0 else { return full }
            var crop = silhouette.rect.insetBy(dx: -1, dy: -1)
            if body.count > 0 {
                let solid = body.rect
                // A native app icon often carries a faint shadow beyond the
                // squircle. Trim that shadow only around a dense square body.
                let ratio = solid.width / solid.height
                let allowance = max(1, min(solid.width, solid.height) * 0.04)
                if (0.96...1.04).contains(ratio),
                   CGFloat(body.count) > 0.85 * solid.width * solid.height,
                   solid.insetBy(dx: -allowance, dy: -allowance).contains(silhouette.rect) {
                    crop = solid
                }
            }
            let sx = full.width / CGFloat(width), sy = full.height / CGFloat(height)
            return CGRect(x: crop.minX * sx, y: crop.minY * sy, width: crop.width * sx, height: crop.height * sy)
                .integral.intersection(full)
        }

        /// If a native glyph reaches into a clipped corner, reduce its scale
        /// just enough to retain that glyph. Most app squircles already fit.
        func scaleInsideRoundedSquare(aspect: CGFloat, radius: CGFloat) -> CGFloat {
            guard !bytes.isEmpty else { return 1 }
            let halfWidth = min(1, aspect) / 2, halfHeight = 0.5 / max(1, aspect)
            let tangent = 0.5 - radius
            var scale: CGFloat = 1
            for row in 0..<height {
                let y = abs(CGFloat(2 * row + 1) / CGFloat(height) - 1) * halfHeight
                guard y > tangent else { continue }
                for col in 0..<width where bytes[row * width + col] > 36 {
                    let x = abs(CGFloat(2 * col + 1) / CGFloat(width) - 1) * halfWidth
                    guard x * scale > tangent, y * scale > tangent,
                          hypot(x * scale - tangent, y * scale - tangent) > radius else { continue }
                    // Intersect the ray from the center with the round corner.
                    let a = x * x + y * y
                    let b = tangent * (x + y)
                    let c = 2 * tangent * tangent - radius * radius
                    scale = min(scale, (b + sqrt(max(0, b * b - a * c))) / a)
                }
            }
            return scale
        }
    }

    let pixels: CGImage
    let alpha: AlphaMap
    let original: CGImage
    let originalAlpha: AlphaMap

    static func make(from image: CGImage) -> TileArtwork {
        let input = AlphaMap(image)
        let opaque = input.isOpaque
        let trim = input.contentBounds(in: image)
        let original = image.cropping(to: trim) ?? image
        let originalAlpha = trim.width == CGFloat(image.width) && trim.height == CGFloat(image.height)
            ? input : AlphaMap(original)
        let n = 512
        let edge = CGFloat(n)
        let space = original.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let bitmap = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8,
                                     bytesPerRow: n * 4, space: space, bitmapInfo: format) else {
            return TileArtwork(pixels: original, alpha: originalAlpha, original: original, originalAlpha: originalAlpha)
        }
        let radius: CGFloat = 0.21
        let square = CGRect(x: 0, y: 0, width: edge, height: edge)
        bitmap.addPath(CGPath(roundedRect: square, cornerWidth: radius * edge, cornerHeight: radius * edge, transform: nil))
        bitmap.clip()
        let aspect = CGFloat(original.width) / CGFloat(original.height)
        let size: CGSize
        if opaque {
            // Opaque file previews fill a square crop, with the whole original
            // available immediately on selection. No synthetic color is added.
            size = CGSize(width: edge * max(1, aspect), height: edge / min(1, aspect))
        } else {
            let fit = edge * originalAlpha.scaleInsideRoundedSquare(aspect: aspect, radius: radius)
            size = CGSize(width: fit * min(1, aspect), height: fit / max(1, aspect))
        }
        bitmap.interpolationQuality = .high
        bitmap.draw(original, in: CGRect(x: (edge - size.width) / 2, y: (edge - size.height) / 2,
                                         width: size.width, height: size.height))
        let pixels = bitmap.makeImage() ?? original
        return TileArtwork(pixels: pixels, alpha: AlphaMap(pixels), original: original, originalAlpha: originalAlpha)
    }
}
