import Foundation
import CoreGraphics

/// Pure geometry for auto-scrolling a horizontal board while a card is dragged near its left or right edge.
enum BoardEdgeScroll {
    /// Width of the active strip at each edge, in points (capped to a third of the viewport so a narrow board keeps a dead centre).
    static let zoneWidth: CGFloat = 80
    /// Scroll speed at the very edge, in points per second.
    static let maxSpeed: CGFloat = 1100

    /// Signed scroll velocity (points per second, negative scrolls left) for a pointer at `pointerX` (0 is the viewport's left edge).
    /// Zero outside the edge zones and outside the viewport; linear up to `maxSpeed` at the edge.
    static func velocity(pointerX: CGFloat, viewportWidth: CGFloat, zone: CGFloat = zoneWidth, maxSpeed: CGFloat = maxSpeed) -> CGFloat {
        guard viewportWidth > 0, pointerX >= 0, pointerX <= viewportWidth else { return 0 }
        let zone = min(zone, viewportWidth / 3)
        guard zone > 0 else { return 0 }
        if pointerX < zone { return -maxSpeed * min(1, (zone - pointerX) / zone) }
        if pointerX > viewportWidth - zone { return maxSpeed * min(1, (pointerX - (viewportWidth - zone)) / zone) }
        return 0
    }

    /// The horizontal offset after moving `delta`, kept inside the scrollable range.
    static func offset(_ current: CGFloat, adding delta: CGFloat, contentWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat {
        min(max(0, current + delta), max(0, contentWidth - viewportWidth))
    }
}
