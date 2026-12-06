import CoreGraphics

enum WindowCoverage {
    case none, partial, full

    /// Subtract each window from the remaining desktop. Overlaps count only once,
    /// and a narrow gap between otherwise tiled windows is still visible desktop.
    static func classify(desktop: CGRect, windows: [CGRect]) -> Self {
        guard !desktop.isEmpty else { return .none }
        var remaining = [desktop]
        var overlaps = false
        for window in windows {
            remaining = remaining.flatMap { rect -> [CGRect] in
                let cut = rect.intersection(window)
                guard !cut.isEmpty else { return [rect] }
                overlaps = true
                return [
                    CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: cut.minY - rect.minY),
                    CGRect(x: rect.minX, y: cut.maxY, width: rect.width, height: rect.maxY - cut.maxY),
                    CGRect(x: rect.minX, y: cut.minY, width: cut.minX - rect.minX, height: cut.height),
                    CGRect(x: cut.maxX, y: cut.minY, width: rect.maxX - cut.maxX, height: cut.height)
                ].filter { !$0.isEmpty }
            }
            if remaining.isEmpty { return .full }
        }
        return overlaps ? .partial : .none
    }
}
