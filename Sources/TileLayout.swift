import CoreGraphics
import Foundation

/// Coordinates are unflipped. A negative angle makes the rows slope down to the right.
struct TileLayout {
    static let angle: CGFloat = -22 * .pi / 180
    private static let cosine = cos(angle)
    private static let sine = sin(angle)
    private static let speed: CGFloat = 60 * CGFloat(2).squareRoot()

    struct Cell {
        let id: Int
        let itemIndex: Int
        /// Unrotated square at the final screen position. The view rotates about its center.
        let frame: CGRect
        var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
    }

    let side: CGFloat
    var iconSide: CGFloat { side - 2 }
    var compactLabelWidth: CGFloat { side - 10 }
    var velocity: CGVector { CGVector(dx: Self.speed * Self.cosine, dy: Self.speed * Self.sine) }

    private let bounds: CGRect
    private let projectedWidth: CGFloat
    private let projectedHeight: CGFloat

    init(_ bounds: CGRect) {
        self.bounds = bounds
        let width = max(0, bounds.width)
        let height = max(0, bounds.height)
        let idealSide = max(88, min(192, width / 9, height / 5), width / 14, height / 9)
        side = (idealSide / 8).rounded() * 8
        projectedWidth = abs(Self.cosine) * width + abs(Self.sine) * height
        projectedHeight = abs(Self.sine) * width + abs(Self.cosine) * height
    }

    func cells(at elapsed: TimeInterval, itemCount: Int, backingScale: CGFloat = 1, staggered: Bool = false) -> [Cell] {
        guard itemCount > 0, !bounds.isEmpty, elapsed.isFinite else { return [] }
        let cosine = Self.cosine, sine = Self.sine
        // Scroll along each row. Use whole pitches for identity and the
        // remaining fraction for positioning so wrapping never resets a visible tile.
        let travel = elapsed / side * Self.speed
        guard abs(travel) < CGFloat(Int.max / 2) else { return [] }
        let passedColumns = Int(floor(travel))
        let phase = travel - CGFloat(passedColumns)

        // Preload a small border, including the antialiased edge of a rotated tile.
        let preload = side * 0.08 + 1 / max(1, backingScale)
        let cornerFactor = abs(cosine) + abs(sine)
        let extra = 0.5 + cornerFactor * preload / side
        let rx = projectedWidth / (2 * side) + extra
        let ry = projectedHeight / (2 * side) + extra
        let rows = Int(ceil(-ry))...Int(floor(ry))
        let reach = side * cornerFactor / 2 + preload
        let visibleCenters = bounds.insetBy(dx: -reach, dy: -reach)
        let count = UInt(itemCount)
        let stride = sourceStride(for: itemCount)
        var result: [Cell] = []
        result.reserveCapacity(Int(ceil(2 * rx + 1)) * rows.count)

        for row in rows {
            let rowPhase = phase + (staggered && !row.isMultiple(of: 2) ? 0.5 : 0)
            let columns = Int(ceil(-rx - rowPhase))...Int(floor(rx - rowPhase))
            let y = CGFloat(row) * side
            let product = UInt(Self.mod(row, by: itemCount)).multipliedFullWidth(by: UInt(stride))
            let rowIndex = count.dividingFullWidth(product).remainder
            let firstColumn = UInt(Self.mod(columns.lowerBound - passedColumns, by: itemCount))
            var source = Int((rowIndex + firstColumn) % count)
            for localColumn in columns {
                let x = (CGFloat(localColumn) + rowPhase) * side
                let column = localColumn - passedColumns
                let center = CGPoint(x: bounds.midX + x * cosine - y * sine,
                                     y: bounds.midY + x * sine + y * cosine)
                if visibleCenters.contains(center) {
                    let frame = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
                    result.append(Cell(id: Self.cellID(row: row, column: column),
                                       itemIndex: source, frame: frame))
                }
                source = source + 1 == itemCount ? 0 : source + 1
            }
        }
        return result
    }

    private func sourceStride(for count: Int) -> Int {
        if count == 1 { return 0 }
        var stride = Int(ceil(projectedWidth / side))
        while Self.gcd(stride, count) != 1 { stride += 1 }
        return stride
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var a = a, b = b
        while b != 0 { (a, b) = (b, a % b) }
        return a
    }

    private static func mod(_ number: Int, by divisor: Int) -> Int {
        let remainder = number % divisor
        return remainder < 0 ? remainder + divisor : remainder
    }

    private static func cellID(row: Int, column: Int) -> Int {
        let high = UInt64(UInt32(truncatingIfNeeded: row)) << 32
        return Int(bitPattern: UInt(high | UInt64(UInt32(truncatingIfNeeded: column))))
    }
}
