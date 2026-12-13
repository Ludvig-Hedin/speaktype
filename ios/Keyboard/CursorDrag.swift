import Foundation

/// One spacebar press. Holding consumes the tap, even if the finger stays still.
struct CursorDrag {
    private enum Phase { case waiting, tap, moving }
    private var phase = Phase.waiting
    private var anchor: CGPoint

    init(at point: CGPoint) { anchor = point }

    var isMoving: Bool { phase == .moving }

    mutating func beginHold() -> Bool {
        guard phase == .waiting else { return false }
        phase = .moving
        return true
    }

    mutating func move(to point: CGPoint) -> Int {
        guard isMoving else {
            if hypot(point.x - anchor.x, point.y - anchor.y) > 12 { phase = .tap }
            return 0
        }
        // Keep sub-character travel so a slow drag and a fast one cover the same distance.
        let step: CGFloat = 10
        let count = Int((point.x - anchor.x) / step)
        anchor.x += CGFloat(count) * step
        return count
    }
}
