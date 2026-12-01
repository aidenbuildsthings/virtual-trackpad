import CoreGraphics
import Foundation

struct PracticeBoard {
    private static let targets = [
        CGPoint(x: 0.66, y: 0.53), CGPoint(x: 0.32, y: 0.72),
        CGPoint(x: 0.39, y: 0.30), CGPoint(x: 0.72, y: 0.33)
    ]

    private var targetIndex = 0
    private var coast: ScrollCoast?
    private(set) var cursor = CGPoint(x: 0.5, y: 0.5)
    private(set) var scrollPosition: CGFloat = 0.5
    private(set) var dragging = false
    var target: CGPoint { Self.targets[targetIndex] }
    var onTarget: Bool { hypot((cursor.x - target.x) * 1.85, cursor.y - target.y) <= 0.068 }

    mutating func handle(_ action: PointerAction, at time: TimeInterval, speed: CGFloat) -> String? {
        switch action {
        case let .move(delta, _):
            coast = nil
            cursor.x = min(0.97, max(0.03, cursor.x + delta.dx * 2.1 * speed))
            cursor.y = min(0.94, max(0.06, cursor.y + delta.dy * 2.3 * speed))
            return nil
        case let .scroll(delta):
            coast = nil
            scroll(delta)
            return "Scroll recognized · the bar shows your movement"
        case let .scrollMomentum(velocity):
            coast = ScrollCoast(velocity: velocity, at: time)
            return "Scroll flick recognized"
        case .stopScrollMomentum:
            coast = nil
            return nil
        case .leftClick:
            if onTarget {
                targetIndex = (targetIndex + 1) % Self.targets.count
                return "Target hit · aim at the next circle"
            }
            return "Pinch recognized · aim the dot at the circle"
        case .press:
            dragging = true
            return "Drag recognized · move your hand, then release"
        case .release:
            dragging = false
            return "Drag released"
        case .rightClick: return "Right-click recognized"
        case .back: return "Back pinch recognized"
        case .forward: return "Forward pinch recognized"
        case .zoomIn: return "Zoom in recognized"
        case .zoomOut: return "Zoom out recognized"
        case let .switchApp(direction): return direction == .left ? "Left flick recognized" : "Right flick recognized"
        }
    }

    mutating func advance(at time: TimeInterval) -> Bool {
        guard let delta = coast?.step(at: time) else {
            coast = nil
            return false
        }
        scroll(delta)
        return true
    }

    mutating func resetMotion() {
        coast = nil
        dragging = false
    }

    private mutating func scroll(_ delta: CGVector) {
        let movement = abs(delta.dy) >= abs(delta.dx) ? delta.dy : delta.dx
        scrollPosition = min(0.96, max(0.04, scrollPosition - movement * 2.6))
    }
}
