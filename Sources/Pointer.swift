import AppKit
import CoreGraphics

final class Pointer {
    var speedMultiplier: CGFloat = 1
    private static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox",
        "com.microsoft.edgemac", "com.brave.Browser"
    ]
    private let source: CGEventSource? = {
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0
        return source
    }()
    private var previousClick: (location: CGPoint, time: TimeInterval, count: Int)?
    private var pressedAt: CGPoint?
    private var scrollRemainder = CGVector.zero
    private var lastScroll: TimeInterval?
    private var scrollCoast: ScrollCoast?
    private var coastOrigin: CGPoint?
    private var coastApp: pid_t?
    var isCoasting: Bool { scrollCoast != nil }

    @discardableResult
    func perform(_ action: PointerAction, at time: TimeInterval) -> Bool {
        switch action {
        case .back, .forward, .zoomIn, .zoomOut:
            stopCoasting()
            return performShortcut(action)
        case let .switchApp(direction):
            stopCoasting()
            previousClick = nil
            return switchApp(direction)
        case let .scrollMomentum(velocity):
            guard pressedAt == nil, let origin = CGEvent(source: nil)?.location else { return false }
            coastOrigin = origin
            coastApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
            scrollCoast = ScrollCoast(velocity: velocity, at: time)
            return true
        case .stopScrollMomentum:
            stopCoasting()
            return true
        default: break
        }
        stopCoasting()
        guard let location = CGEvent(source: nil)?.location else { return false }
        switch action {
        case let .move(delta, dragging):
            let screens = NSScreen.screens.compactMap { screen -> CGRect? in
                let key = NSDeviceDescriptionKey("NSScreenNumber")
                guard let number = screen.deviceDescription[key] as? NSNumber else { return nil }
                return CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
            }
            let screen = screens.first { $0.contains(location) } ?? CGDisplayBounds(CGMainDisplayID())
            let target = CGPoint(x: location.x + delta.dx * screen.width * 2.1 * speedMultiplier,
                                 y: location.y + delta.dy * screen.height * 2.3 * speedMultiplier)
            let visible = visiblePosition(target, in: screens)
            if visible != location {
                post(dragging ? .leftMouseDragged : .mouseMoved, at: visible, button: .left,
                     count: dragging ? 1 : nil)
            }
        case .leftClick:
            let count: Int
            if let previousClick, time - previousClick.time <= NSEvent.doubleClickInterval,
               hypot(location.x - previousClick.location.x, location.y - previousClick.location.y) <= 5 {
                count = previousClick.count + 1
            } else {
                count = 1
            }
            previousClick = (location, time, count)
            post(.leftMouseDown, at: location, button: .left, count: count)
            post(.leftMouseUp, at: location, button: .left, count: count)
        case .rightClick:
            previousClick = nil
            post(.rightMouseDown, at: location, button: .right, count: 1)
            post(.rightMouseUp, at: location, button: .right, count: 1)
        case .press:
            previousClick = nil
            pressedAt = location
            post(.leftMouseDown, at: location, button: .left, count: 1)
        case .release:
            release(at: location)
        case let .scroll(delta):
            postScroll(delta, at: time)
        case .back, .forward, .zoomIn, .zoomOut, .switchApp, .scrollMomentum, .stopScrollMomentum: return false
        }
        return true
    }

    func advanceMomentum(at time: TimeInterval) {
        guard scrollCoast != nil else { return }
        guard let origin = coastOrigin, let position = CGEvent(source: nil)?.location,
              hypot(origin.x - position.x, origin.y - position.y) < 4,
              coastApp == NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let delta = scrollCoast?.step(at: time) else {
            stopCoasting()
            return
        }
        postScroll(delta, at: time)
    }

    private func stopCoasting() {
        guard scrollCoast != nil else { return }
        scrollCoast = nil
        coastOrigin = nil
        coastApp = nil
        scrollRemainder = .zero
        lastScroll = nil
    }

    private func postScroll(_ delta: CGVector, at time: TimeInterval) {
        if let lastScroll, time - lastScroll > 0.12 { scrollRemainder = .zero }
        lastScroll = time
        let x = max(-100, min(100, delta.dx * -1550 + scrollRemainder.dx))
        let y = max(-100, min(100, delta.dy * 1550 + scrollRemainder.dy))
        let horizontal = Int32(x.rounded(.towardZero))
        let vertical = Int32(y.rounded(.towardZero))
        scrollRemainder = CGVector(dx: x - CGFloat(horizontal), dy: y - CGFloat(vertical))
        guard horizontal != 0 || vertical != 0 else { return }
        let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                            wheel1: vertical, wheel2: horizontal, wheel3: 0)
        event?.post(tap: .cghidEventTap)
    }

    private func switchApp(_ direction: AppSwitchDirection) -> Bool {
        let workspace = NSWorkspace.shared
        let current = workspace.frontmostApplication?.processIdentifier
        let apps = workspace.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated
                && $0.processIdentifier != NSRunningApplication.current.processIdentifier && $0.bundleURL != nil
        }
        let currentIndex = apps.firstIndex { $0.processIdentifier == current }
        guard let index = direction.targetIndex(current: currentIndex, count: apps.count),
              let url = apps[index].bundleURL else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.addsToRecentItems = false
        workspace.openApplication(at: url, configuration: configuration)
        return true
    }

    var supportsZoom: Bool {
        guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return Self.shortcut(for: .zoomIn, in: id) != nil
    }

    static func shortcut(for action: PointerAction, in id: String) -> (key: CGKeyCode, flags: CGEventFlags)? {
        let browser = browsers.contains(id)
        switch action {
        case .back where browser || id == "com.apple.finder": return (33, .maskCommand) // [
        case .forward where browser || id == "com.apple.finder": return (30, .maskCommand) // ]
        case .zoomIn where browser || id == "com.apple.Preview": return (24, [.maskCommand, .maskShift]) // +
        case .zoomOut where browser || id == "com.apple.Preview": return (27, .maskCommand) // -
        default: return nil
        }
    }

    private func performShortcut(_ action: PointerAction) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              let shortcut = Self.shortcut(for: action, in: id),
              let down = CGEvent(keyboardEventSource: source, virtualKey: shortcut.key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: shortcut.key, keyDown: false) else { return false }
        down.flags = shortcut.flags
        up.flags = shortcut.flags
        down.postToPid(app.processIdentifier)
        up.postToPid(app.processIdentifier)
        return true
    }

    func reset() {
        stopCoasting()
        if let pressedAt { release(at: CGEvent(source: nil)?.location ?? pressedAt) }
        previousClick = nil
        scrollRemainder = .zero
        lastScroll = nil
    }

    private func release(at location: CGPoint) {
        guard pressedAt != nil else { return }
        post(.leftMouseUp, at: location, button: .left, count: 1)
        pressedAt = nil
    }

    private func post(_ type: CGEventType, at location: CGPoint, button: CGMouseButton, count: Int?) {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location,
                            mouseButton: button)
        if let count { event?.setIntegerValueField(.mouseEventClickState, value: Int64(count)) }
        event?.post(tap: .cghidEventTap)
    }

    private func visiblePosition(_ target: CGPoint, in screens: [CGRect]) -> CGPoint {
        if screens.contains(where: { $0.contains(target) }) { return target }
        let positions = screens.map { screen in
            CGPoint(x: max(screen.minX, min(screen.maxX - 1, target.x)),
                    y: max(screen.minY, min(screen.maxY - 1, target.y)))
        }
        return positions.min {
            hypot($0.x - target.x, $0.y - target.y) < hypot($1.x - target.x, $1.y - target.y)
        } ?? target
    }
}
