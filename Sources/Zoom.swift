import Foundation

struct TwoHandZoom {
    struct Result {
        let consumesFrame: Bool
        var step: PointerAction?
    }

    private var began: TimeInterval?
    private var lastSeen: TimeInterval?
    private var filteredSpan: CGFloat?
    private var reference: CGFloat?
    private var lastStep: TimeInterval = -.infinity
    private var interrupted = false
    var isTracking: Bool { began != nil }
    var isActive: Bool { reference != nil }

    mutating func update(primary: HandPose?, secondary: HandPose?, threshold: CGFloat,
                         at time: TimeInterval) -> Result {
        let limit = threshold + (isTracking ? 0.11 : 0)
        func contact(_ hand: HandPose?) -> CGPoint? {
            guard let hand, let gap = hand.indexPinchRatio, gap <= limit,
                  let index = hand.points[.indexTip], let thumb = hand.points[.thumbTip] else { return nil }
            return CGPoint(x: (index.x + thumb.x) * 0.5 * hand.aspect, y: (index.y + thumb.y) * 0.5)
        }
        let span: CGFloat?
        if let a = contact(primary), let b = contact(secondary) {
            span = hypot(a.x - b.x, a.y - b.y)
        } else {
            span = nil
        }
        return update(span: span, at: time)
    }

    mutating func update(span: CGFloat?, at time: TimeInterval) -> Result {
        if let lastSeen, time - lastSeen > 0.17 { self = TwoHandZoom() }
        guard let span, span.isFinite, span >= 0.15 else {
            interrupted = isTracking
            return Result(consumesFrame: isTracking)
        }
        let dt = time - (lastSeen ?? time)
        lastSeen = time
        if began == nil { began = time }
        let measured = log(span)
        if interrupted || abs(measured - (filteredSpan ?? measured)) > 0.32 {
            filteredSpan = measured
            if isActive { reference = measured }
            interrupted = false
        }
        let previous = filteredSpan ?? measured
        let filtered = previous + (1 - exp(-max(0, dt) / 0.035)) * (measured - previous)
        filteredSpan = filtered
        guard let began, time - began >= 0.10 else { return Result(consumesFrame: true) }
        guard let reference else {
            self.reference = filtered
            return Result(consumesFrame: true)
        }
        let change = filtered - reference
        guard abs(change) >= 0.145, time - lastStep >= 0.13 else { return Result(consumesFrame: true) }
        self.reference = filtered
        lastStep = time
        return Result(consumesFrame: true, step: change > 0 ? .zoomIn : .zoomOut)
    }
}
