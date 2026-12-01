import Foundation

struct PinchCalibration {
    private(set) var openRatio: CGFloat?
    private var samples: [(time: TimeInterval, gap: CGFloat)] = []

    var prompt: String {
        openRatio == nil
            ? "1 of 2 · Hold your thumb and index finger comfortably apart."
            : "2 of 2 · Touch thumb to index and hold still."
    }

    mutating func update(ratio: CGFloat?, at time: TimeInterval) -> CGFloat? {
        guard let ratio, ratio.isFinite, ratio >= 0,
              openRatio == nil ? ratio >= 0.45 : ratio <= 0.26 else {
            samples.removeAll(keepingCapacity: true)
            return nil
        }
        if let last = samples.last, time - last.time > 0.18 || time <= last.time {
            samples.removeAll(keepingCapacity: true)
        }
        samples.append((time, ratio))
        samples.removeAll { time - $0.time > 0.55 }
        guard samples.count >= 5, let first = samples.first, time - first.time >= 0.36 else { return nil }
        let gaps = samples.map(\.gap).sorted()
        let tolerance: CGFloat = openRatio == nil ? 0.16 : 0.065
        guard gaps[gaps.count * 9 / 10] - gaps[gaps.count / 10] <= tolerance else { return nil }
        let median = gaps[gaps.count / 2]
        samples.removeAll(keepingCapacity: true)
        guard let openRatio else {
            self.openRatio = median
            return nil
        }
        return min(0.29, max(0.13, median + 0.23 * (openRatio - median)))
    }
}
