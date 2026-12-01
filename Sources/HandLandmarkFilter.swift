import CoreGraphics
import Foundation

struct HandLandmarkFilter {
    typealias Joint = HandPose.Joint
    private static let palmJoints: [Joint] = [.wrist, .indexMCP, .middleMCP, .ringMCP, .littleMCP]
    private var previousRaw: [Joint: CGPoint] = [:]
    private var filtered: [Joint: CGPoint] = [:]
    private var seen: [Joint: TimeInterval] = [:]
    private var lastTime: TimeInterval?

    mutating func reset() { self = HandLandmarkFilter() }

    mutating func update(points: [Joint: CGPoint], confidence: [Joint: Float],
                         aspect: CGFloat, at time: TimeInterval) -> HandPose {
        let raw = points.filter { joint, p in
            p.x.isFinite && p.y.isFinite && (confidence[joint] ?? 1) >= 0.20
        }
        let dt = time - (lastTime ?? time)
        let shifts = Self.palmJoints.compactMap { joint -> CGVector? in
            guard let old = previousRaw[joint], let p = raw[joint] else { return nil }
            return CGVector(dx: p.x - old.x, dy: p.y - old.y)
        }
        var next = raw
        if dt > 0, dt <= 0.11, shifts.count >= 3, aspect > 0 {
            func median(_ values: [CGFloat]) -> CGFloat {
                let sorted = values.sorted()
                return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
            }
            let translation = CGVector(dx: median(shifts.map(\.dx)), dy: median(shifts.map(\.dy)))
            let scale: CGFloat
            if let wrist = raw[.wrist], let middle = raw[.middleMCP] {
                scale = max(0.04, hypot((middle.x - wrist.x) * aspect, middle.y - wrist.y))
            } else {
                scale = 0.12
            }
            // Move the previous pose with the palm before filtering each finger's articulation.
            // This preserves the immediate response of the whole hand during a sweep.
            if hypot(translation.dx * aspect, translation.dy) < max(0.12, 1.2 * scale) {
                for (joint, current) in raw {
                    guard let previous = filtered[joint] else { continue }
                    let predicted = CGPoint(x: previous.x + translation.dx, y: previous.y + translation.dy)
                    let dx = current.x - predicted.x, dy = current.y - predicted.y
                    let speed = hypot(dx * aspect, dy) / (scale * dt)
                    let responsiveness = min(1, max(0, (speed - 0.22) / 1.7))
                    let noise = 1 - CGFloat(confidence[joint] ?? 1)
                    let tau = 0.009 + (1 - responsiveness) * (0.026 + 0.017 * noise)
                    let weight = 1 - exp(-dt / tau)
                    next[joint] = CGPoint(x: predicted.x + weight * dx, y: predicted.y + weight * dy)
                }
                // Bridge one or two missing palm anchors. Contact still requires two observed tips.
                for joint in Self.palmJoints where raw[joint] == nil {
                    if let previous = filtered[joint], time - (seen[joint] ?? -.infinity) <= 0.065 {
                        next[joint] = CGPoint(x: previous.x + translation.dx, y: previous.y + translation.dy)
                    }
                }
            }
        }
        for joint in raw.keys { seen[joint] = time }
        previousRaw = raw
        filtered = next
        lastTime = time
        return HandPose(points: next, aspect: aspect, confidence: confidence)
    }
}
