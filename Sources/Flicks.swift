import CoreGraphics
import Foundation

enum AppSwitchDirection: Equatable {
    case left, right

    func targetIndex(current: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return self == .right ? 0 : count - 1 }
        guard count > 1 else { return nil }
        return (current + (self == .right ? 1 : count - 1)) % count
    }
}

struct AppFlick {
    private var path = FlickPath()
    private var firedAt: TimeInterval?
    private var stillSince: TimeInterval?

    mutating func update(position: CGPoint?, at time: TimeInterval) -> AppSwitchDirection? {
        guard let position else {
            path = FlickPath()
            if stillSince == nil { stillSince = time }
            return nil
        }
        let speed = path.update(position, at: time, minimumSpeed: 0.23)
        if let firedAt {
            if speed < 0.15 {
                if stillSince == nil { stillSince = time }
            } else if let stillSince, time - stillSince < 0.06 {
                self.stillSince = nil
            }
            guard time - firedAt >= 0.26, let stillSince, time - stillSince >= 0.06 else { return nil }
            self.firedAt = nil
        }
        stillSince = nil
        guard let flick = path.flick, abs(flick.travel.dx) >= 0.030,
              abs(flick.velocity.dx) >= 0.32, abs(flick.travel.dx) > abs(flick.travel.dy) * 1.7 else { return nil }
        firedAt = time
        path.clearRun()
        return flick.travel.dx > 0 ? .right : .left
    }
}

struct ScrollFlick {
    struct Result {
        var action: PointerAction?
        var blocksDirect = false
    }

    private var path = FlickPath()
    private var seed: (velocity: CGVector, time: TimeInterval)?
    private var lastPosition: CGPoint?
    private var missingSince: TimeInterval?
    private var coast: (position: CGPoint, time: TimeInterval)?

    mutating func interrupt() -> Result {
        let action: PointerAction? = coast == nil ? nil : .stopScrollMomentum
        self = ScrollFlick()
        return Result(action: action)
    }

    mutating func update(position: CGPoint?, at time: TimeInterval) -> Result {
        if let coast, time - coast.time > ScrollCoast.duration { self.coast = nil }
        guard let position else {
            if missingSince == nil { missingSince = time }
            guard let missingSince, time - missingSince >= 0.029 else {
                return Result(blocksDirect: coast != nil)
            }
            path = FlickPath()
            if let lastPosition, let action = startCoast(from: lastPosition, at: time) {
                self.lastPosition = nil
                return Result(action: action, blocksDirect: true)
            }
            lastPosition = nil
            return Result(blocksDirect: coast != nil)
        }
        let wasReleased = missingSince.map { time - $0 >= 0.065 } ?? false
        missingSince = nil
        let speed = path.update(position, at: time, minimumSpeed: 0.27)
        guard speed.isFinite else {
            seed = nil
            return Result(blocksDirect: coast != nil)
        }
        if let seed, let lastPosition, speed >= 0.22 {
            let dot = (position.x - lastPosition.x) * seed.velocity.dx
                + (position.y - lastPosition.y) * seed.velocity.dy
            if dot < 0 { self.seed = nil }
        }
        lastPosition = position
        if let coast {
            guard wasReleased || hypot(position.x - coast.position.x, position.y - coast.position.y) >= 0.012 else {
                return Result(blocksDirect: true)
            }
            self.coast = nil
            return Result(action: .stopScrollMomentum)
        }
        if let flick = path.flick, hypot(flick.travel.dx, flick.travel.dy) >= 0.021,
           hypot(flick.velocity.dx, flick.velocity.dy) >= 0.37 {
            seed = (flick.velocity, time)
        } else if speed < 0.22, let action = startCoast(from: position, at: time) {
            return Result(action: action, blocksDirect: true)
        }
        return Result()
    }

    private mutating func startCoast(from position: CGPoint, at time: TimeInterval) -> PointerAction? {
        defer { seed = nil }
        guard let seed, time - seed.time <= 0.14 else { return nil }
        var velocity = seed.velocity
        if abs(velocity.dx) < abs(velocity.dy) * 0.4 { velocity.dx = 0 }
        if abs(velocity.dy) < abs(velocity.dx) * 0.4 { velocity.dy = 0 }
        coast = (position, time)
        path.clearRun()
        return .scrollMomentum(velocity)
    }
}

struct ScrollCoast {
    static let duration = 0.70
    private static let decay = 0.21
    private let velocity: CGVector
    private let began: TimeInterval
    private var last: TimeInterval

    init(velocity: CGVector, at time: TimeInterval) {
        let magnitude = hypot(velocity.dx, velocity.dy)
        let scale = magnitude > 1.35 ? 1.35 / magnitude : 1
        self.velocity = CGVector(dx: velocity.dx * scale, dy: velocity.dy * scale)
        began = time
        last = time
    }

    mutating func step(at time: TimeInterval) -> CGVector? {
        guard time >= last, time - began < Self.duration, time - last < 0.12 else { return nil }
        let before = exp(-(last - began) / Self.decay)
        let after = exp(-(time - began) / Self.decay)
        last = time
        let distance = Self.decay * (before - after)
        return CGVector(dx: velocity.dx * distance, dy: velocity.dy * distance)
    }
}

private struct FlickPath {
    private struct Segment {
        let delta: CGVector
        let duration: TimeInterval
        let end: TimeInterval
    }

    private var previous: (position: CGPoint, time: TimeInterval)?
    private var segments: [Segment] = []

    var flick: (travel: CGVector, velocity: CGVector)? {
        guard segments.count >= 2 else { return nil }
        var travel = CGVector.zero
        var duration = 0.0
        for segment in segments {
            travel.dx += segment.delta.dx
            travel.dy += segment.delta.dy
            duration += segment.duration
        }
        return (travel, CGVector(dx: travel.dx / duration, dy: travel.dy / duration))
    }

    mutating func clearRun() { segments.removeAll(keepingCapacity: true) }

    mutating func update(_ position: CGPoint, at time: TimeInterval, minimumSpeed: CGFloat) -> CGFloat {
        defer { previous = (position, time) }
        guard let previous, time > previous.time, time - previous.time <= 0.145 else {
            clearRun()
            return 0
        }
        let duration = time - previous.time
        let delta = CGVector(dx: position.x - previous.position.x, dy: position.y - previous.position.y)
        let distance = hypot(delta.dx, delta.dy)
        let speed = distance / duration
        guard distance <= 0.035 + 1.9 * duration else {
            clearRun()
            return .infinity
        }
        if speed < minimumSpeed {
            clearRun()
            return speed
        }
        if let last = segments.last {
            let dot = last.delta.dx * delta.dx + last.delta.dy * delta.dy
            if dot < 0.65 * distance * hypot(last.delta.dx, last.delta.dy) { clearRun() }
        }
        segments.removeAll { time - $0.end > 0.15 }
        segments.append(Segment(delta: delta, duration: duration, end: time))
        return speed
    }
}
