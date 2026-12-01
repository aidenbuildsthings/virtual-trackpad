import CoreGraphics
import Foundation
import Vision

enum Gesture: Equatable {
    case rest, point, leftPinch, rightPinch, backPinch, forwardPinch, scroll, appSwipe

    var isPinch: Bool {
        switch self {
        case .leftPinch, .rightPinch, .backPinch, .forwardPinch: return true
        case .rest, .point, .scroll, .appSwipe: return false
        }
    }
}

struct HandPose {
    typealias Joint = VNHumanHandPoseObservation.JointName
    let points: [Joint: CGPoint]
    let aspect: CGFloat
    let confidence: [Joint: Float]

    init(points: [Joint: CGPoint], aspect: CGFloat, confidence: [Joint: Float] = [:]) {
        self.points = points
        self.aspect = aspect
        self.confidence = confidence
    }

    // Vision normalizes each image axis separately. Use image-height units for geometry.
    private func point(_ joint: Joint) -> CGPoint? {
        points[joint].map { CGPoint(x: $0.x * aspect, y: $0.y) }
    }

    private var palmGeometry: (length: CGFloat, wrist: CGPoint, knuckles: CGPoint)? {
        guard aspect > 0, let wrist = point(.wrist), let index = point(.indexMCP),
              let middle = point(.middleMCP) else { return nil }
        let knuckles = midpoint(index, middle)
        // Palm width keeps the pinch scale usable when the wrist points toward the lens.
        let width = point(.littleMCP).map { distance(index, $0) } ?? 0
        let length = max(distance(wrist, knuckles), 0.95 * width)
        guard length > 0.035 else { return nil }
        return (length, wrist, knuckles)
    }

    private func gap(to tip: Joint, palm: CGFloat, minimumConfidence: Float) -> CGFloat? {
        guard (confidence[.thumbTip] ?? 1) >= minimumConfidence, (confidence[tip] ?? 1) >= minimumConfidence,
              let thumb = point(.thumbTip), let finger = point(tip) else { return nil }
        return distance(thumb, finger) / palm
    }

    var indexPinchRatio: CGFloat? {
        guard let palm = palmGeometry else { return nil }
        return gap(to: .indexTip, palm: palm.length, minimumConfidence: 0.30)
    }

    func classify(holding: Gesture, pinchThreshold: CGFloat = 0.25) -> GestureSample? {
        guard let palm = palmGeometry else { return nil }
        let length = palm.length
        let threshold = min(0.29, max(0.13, pinchThreshold))
        let center = midpoint(palm.wrist, palm.knuckles)
        func sample(_ gesture: Gesture?) -> GestureSample? {
            // The fingertip gives a pointed finger fine control with the wrist planted.
            // Dragging uses the palm so squeezing the pinch does not pull the cursor.
            let mode = gesture ?? holding
            let aim: CGPoint
            if mode == .point, let tip = point(.indexTip) ?? point(.indexDIP) {
                aim = CGPoint(x: 0.80 * center.x + 0.20 * tip.x, y: 0.80 * center.y + 0.20 * tip.y)
            } else {
                aim = center
            }
            return GestureSample(gesture: gesture, anchor: CGPoint(x: 1 - aim.x / aspect, y: 1 - aim.y))
        }

        func extended(_ baseJoint: Joint, _ bendJoint: Joint, _ distalJoint: Joint, _ tipJoint: Joint,
                      relaxed: Bool = false) -> Bool? {
            guard let base = point(baseJoint), let bend = point(bendJoint) else { return nil }
            // A sharply folded middle segment also identifies a curled finger when its tip is hidden.
            if let distal = point(distalJoint) {
                let proximalX = bend.x - base.x, proximalY = bend.y - base.y
                let projection = proximalX * (distal.x - bend.x) + proximalY * (distal.y - bend.y)
                if projection < -0.035 * length * hypot(proximalX, proximalY) { return false }
            }
            let tip = point(tipJoint)
            guard let fingerEnd = tip ?? point(distalJoint) else { return nil }
            let proximal = CGVector(dx: bend.x - base.x, dy: bend.y - base.y)
            let distal = CGVector(dx: fingerEnd.x - bend.x, dy: fingerEnd.y - bend.y)
            let lengths = hypot(proximal.dx, proximal.dy) * hypot(distal.dx, distal.dy)
            let dot = proximal.dx * distal.dx + proximal.dy * distal.dy
            let straight = lengths > 0 && dot > (relaxed ? 0.10 : 0.34) * lengths
                && distance(fingerEnd, palm.wrist) > distance(bend, palm.wrist) + (relaxed ? 0.035 : 0.07) * length
                && distance(fingerEnd, base) > (relaxed ? 1.15 : 1.28) * distance(bend, base)
            return tip != nil || straight ? straight : nil
        }

        let tips: [(gesture: Gesture, joint: Joint)] = [
            (.leftPinch, .indexTip), (.rightPinch, .middleTip), (.backPinch, .ringTip), (.forwardPinch, .littleTip)
        ]
        if let contact = tips.first(where: { $0.gesture == holding }) {
            guard let gap = gap(to: contact.joint, palm: length, minimumConfidence: 0.20) else { return sample(nil) }
            let release = holding == .leftPinch ? threshold + 0.11 : 0.34
            if gap <= release { return sample(holding) }
        }

        let indexUp = extended(.indexMCP, .indexPIP, .indexDIP, .indexTip, relaxed: true)
        let middleUp = extended(.middleMCP, .middlePIP, .middleDIP, .middleTip, relaxed: true)
        let ringUp = extended(.ringMCP, .ringPIP, .ringDIP, .ringTip, relaxed: holding == .appSwipe)
        let littleUp = extended(.littleMCP, .littlePIP, .littleDIP, .littleTip)
        let twoRaised = indexUp == true && middleUp == true
        let openPalm = twoRaised && ringUp == true && littleUp == true

        if !holding.isPinch {
            // Compare all fingertips, including those that cannot initiate this pose.
            // An overlapping pair of fingertips supplies too little evidence to choose either action.
            let candidates = tips.compactMap { finger -> (gesture: Gesture, joint: Joint, gap: CGFloat)? in
                guard let gap = gap(to: finger.joint, palm: length, minimumConfidence: 0.20) else { return nil }
                return (finger.gesture, finger.joint, gap)
            }.sorted { $0.gap < $1.gap }
            if let closest = candidates.first {
                let navigation = closest.gesture == .backPinch || closest.gesture == .forwardPinch
                let entry = closest.gesture == .leftPinch ? threshold : (navigation ? 0.18 : 0.21)
                let clearance = navigation ? 0.12 : 0.055
                let distinct = candidates.count >= 2
                    ? candidates[1].gap - closest.gap >= clearance
                    : closest.gesture == .leftPinch && closest.gap <= 0.14
                let confident = gap(to: closest.joint, palm: length, minimumConfidence: navigation ? 0.32 : 0.24) != nil
                if distinct && confident && closest.gap <= entry {
                    let otherOuterTip: Joint = closest.gesture == .backPinch ? .littleTip : .ringTip
                    if navigation && twoRaised && candidates.contains(where: { $0.joint == otherOuterTip }) {
                        return sample(closest.gesture)
                    }
                    if !openPalm {
                        if closest.gesture == .leftPinch { return sample(.leftPinch) }
                        if closest.gesture == .rightPinch && indexUp == true && middleUp != true {
                            return sample(.rightPinch)
                        }
                    }
                }
            }
        }

        if openPalm { return sample(.rest) }
        if twoRaised && ringUp == true && (littleUp == false || (littleUp == nil && holding == .appSwipe)) {
            return sample(.appSwipe)
        }
        if twoRaised && ringUp != true && littleUp != true {
            return sample(.scroll)
        }
        if indexUp == true { return sample(.point) }
        return sample(holding.isPinch || indexUp == false ? .rest : nil)
    }
}

struct GestureSample {
    let gesture: Gesture?
    let anchor: CGPoint
}

enum PointerAction: Equatable {
    case move(CGVector, dragging: Bool)
    case scroll(CGVector)
    case scrollMomentum(CGVector), stopScrollMomentum
    case switchApp(AppSwitchDirection)
    case leftClick, rightClick, press, release, back, forward, zoomIn, zoomOut
}

struct GestureTracker {
    private(set) var gesture = Gesture.rest
    private(set) var dragging = false
    private var candidate: (gesture: Gesture, since: TimeInterval)?
    private var pinchStart: TimeInterval?
    private var lostPinchingHand = false
    private var lastEvidence: TimeInterval?
    private var interrupted = false
    private var ready = false
    private var motion = MotionFilter()
    private var appFlick = AppFlick()
    private var scrollFlick = ScrollFlick()

    mutating func update(_ sample: GestureSample?, at time: TimeInterval) -> [PointerAction] {
        let age = time - (lastEvidence ?? time)
        var actions = age >= 0.23 ? reset() : []
        let appPosition = !dragging && sample?.gesture == .appSwipe ? sample?.anchor : nil
        if let direction = appFlick.update(position: appPosition, at: time) {
            scrollFlick = ScrollFlick()
            actions.append(.switchApp(direction))
            return actions
        }
        let scrolling: ScrollFlick.Result
        if sample?.gesture?.isPinch == true || sample?.gesture == .appSwipe {
            scrolling = scrollFlick.interrupt()
        } else {
            let scrollPosition = sample?.gesture == .scroll ? sample?.anchor : nil
            scrolling = scrollFlick.update(position: scrollPosition, at: time)
        }
        if let action = scrolling.action { actions.append(action) }
        guard let sample, let observed = sample.gesture else {
            interrupted = true
            if sample == nil && gesture.isPinch { lostPinchingHand = true }
            if age >= 0.12 {
                candidate = nil
                motion = MotionFilter()
            } else if let sample, candidate == nil {
                appendMotion(from: sample.anchor, at: time, blocksScroll: scrolling.blocksDirect, to: &actions)
            }
            return actions
        }

        let longInterruption = interrupted && age >= 0.12
        if (lostPinchingHand || longInterruption) && gesture.isPinch && observed != gesture { pinchStart = nil }
        interrupted = false
        lostPinchingHand = false
        lastEvidence = time

        if observed != gesture {
            let isPinchRelease = gesture.isPinch && !observed.isPinch
            let sameTransition = candidate?.gesture == observed || (isPinchRelease && candidate?.gesture.isPinch == false)
            if !sameTransition || longInterruption {
                candidate = (observed, time)
            }
            let delay: TimeInterval
            if gesture.isPinch {
                delay = 0.016
            } else {
                switch observed {
                case .leftPinch, .rightPinch: delay = 0.016
                case .backPinch, .forwardPinch: delay = 0.055
                case .point, .appSwipe: delay = 0.024
                case .scroll: delay = 0.025
                case .rest: delay = 0.052
                }
            }
            if let candidate, time - candidate.since >= delay {
                actions += transition(to: observed, since: candidate.since)
            } else {
                return actions
            }
        } else {
            candidate = nil
            if !gesture.isPinch { ready = true }
        }

        if gesture == .leftPinch, !dragging, let pinchStart, time - pinchStart >= 0.36 {
            dragging = true
            actions.append(.press)
            motion = MotionFilter()
        }
        appendMotion(from: sample.anchor, at: time, blocksScroll: scrolling.blocksDirect, to: &actions)
        return actions
    }

    mutating func reset() -> [PointerAction] {
        let actions: [PointerAction] = dragging ? [.release] : []
        self = GestureTracker()
        return actions
    }

    private mutating func transition(to next: Gesture, since: TimeInterval) -> [PointerAction] {
        var actions: [PointerAction] = []
        if dragging {
            actions.append(.release)
            dragging = false
        } else if let pinchStart, !next.isPinch, since - pinchStart >= 0.029 {
            let held = since - pinchStart
            switch gesture {
            case .leftPinch where held <= 0.48: actions.append(.leftClick)
            case .rightPinch where held < 0.65: actions.append(.rightClick)
            case .backPinch where held < 0.75: actions.append(.back)
            case .forwardPinch where held < 0.75: actions.append(.forward)
            default: break
            }
        }

        pinchStart = next.isPinch && !gesture.isPinch && ready ? since : nil
        ready = !next.isPinch
        gesture = next
        candidate = nil
        motion = MotionFilter()
        return actions
    }

    private mutating func appendMotion(from anchor: CGPoint, at time: TimeInterval, blocksScroll: Bool,
                                       to actions: inout [PointerAction]) {
        let scroll = gesture == .scroll
        if scroll || gesture == .point || dragging,
           let delta = motion.update(anchor, at: time, scroll: scroll) {
            if scroll && blocksScroll { return }
            actions.append(scroll ? .scroll(delta) : .move(delta, dragging: dragging))
        }
    }
}

private struct MotionFilter {
    private var previous: (position: CGPoint, time: TimeInterval)?
    private var filtered = CGPoint.zero
    private var reference = CGPoint.zero
    private var velocity = CGVector.zero
    private var pathSpeed: CGFloat = 0

    mutating func update(_ position: CGPoint, at time: TimeInterval, scroll: Bool) -> CGVector? {
        defer { previous = (position, time) }
        guard let previous, time > previous.time else {
            filtered = position
            reference = position
            return nil
        }
        let dt = time - previous.time
        let dx = position.x - previous.position.x
        let dy = position.y - previous.position.y
        let previousSpeed = hypot(velocity.dx, velocity.dy)
        let maximumStep = min(0.17, 0.024 + dt * (0.72 + min(previousSpeed * 2, 1.2)))
        guard dt < 0.23, hypot(dx, dy) <= maximumStep else {
            filtered = position
            reference = position
            velocity = .zero
            pathSpeed = 0
            return nil
        }

        let velocityWeight = 1 - exp(-dt / 0.05)
        velocity.dx += velocityWeight * (dx / dt - velocity.dx)
        velocity.dy += velocityWeight * (dy / dt - velocity.dy)
        pathSpeed += velocityWeight * (hypot(dx, dy) / dt - pathSpeed)
        let speed = hypot(velocity.dx, velocity.dy)
        // Back-and-forth tremor has a low net velocity relative to the distance travelled.
        let coherence = min(1, speed / max(0.0001, pathSpeed))
        let excursion = hypot(position.x - reference.x, position.y - reference.y)
        let intent = min(1, max(0, (excursion - 0.004) / 0.009))
        let response = min(1, speed / 0.33) * coherence * intent
        let idleTime = scroll ? 0.092 : 0.082
        let timeConstant = idleTime + (0.012 - idleTime) * response
        let weight = 1 - exp(-dt / timeConstant)
        filtered.x += weight * (position.x - filtered.x)
        filtered.y += weight * (position.y - filtered.y)

        // Recover some of the filtering delay on coherent motion, bounded by the latest measurement.
        let lead = min(dt / 2, 0.014) * response
        func estimate(_ smooth: CGFloat, _ raw: CGFloat, _ velocity: CGFloat) -> CGFloat {
            let prediction = smooth + velocity * lead
            return min(max(smooth, raw), max(min(smooth, raw), prediction))
        }
        let offset = CGVector(dx: estimate(filtered.x, position.x, velocity.dx) - reference.x,
                              dy: estimate(filtered.y, position.y, velocity.dy) - reference.y)
        let magnitude = hypot(offset.dx, offset.dy)
        let radius = (scroll ? 0.0032 : 0.0030) * (1 - 0.82 * response)
        guard magnitude > radius else { return nil }
        let excess = (magnitude - radius) / magnitude
        let delta = CGVector(dx: offset.dx * excess, dy: offset.dy * excess)
        reference.x += delta.dx
        reference.y += delta.dy
        let gain = scroll ? 0.60 + 0.40 * response : 0.45 + 0.55 * response
        var output = CGVector(dx: delta.dx * gain, dy: delta.dy * gain)
        if scroll {
            // Remove sideways drift during predominantly vertical or horizontal scrolling.
            if abs(output.dx) < abs(output.dy) * 0.33 { output.dx = 0 }
            else if abs(output.dy) < abs(output.dx) * 0.33 { output.dy = 0 }
        }
        return output
    }
}

private func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
    CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
}

private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
    hypot(a.x - b.x, a.y - b.y)
}
