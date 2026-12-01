import AppKit
import AVFoundation

final class Preview: NSView {
    private let video: AVCaptureVideoPreviewLayer
    private let overlay = HandOverlay()

    init(session: AVCaptureSession) {
        video = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        video.videoGravity = .resizeAspect
        layer?.addSublayer(video)
        addSubview(overlay)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = bounds
        overlay.frame = bounds
        CATransaction.commit()
    }

    func mirrorVideo() {
        guard let connection = video.connection else { return }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        } else {
            video.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        }
    }

    func update(_ pose: HandPose?, secondary: HandPose? = nil, aspect: CGFloat, active: Bool) {
        overlay.pose = pose
        overlay.secondary = secondary
        overlay.aspect = aspect
        overlay.active = active
        overlay.needsDisplay = true
    }

    func showPractice(_ board: PracticeBoard?) {
        overlay.practice = board
        overlay.needsDisplay = true
    }
}

private final class HandOverlay: NSView {
    var pose: HandPose?
    var secondary: HandPose?
    var aspect: CGFloat = 4 / 3
    var active = false
    var practice: PracticeBoard?

    private static let chains: [[HandPose.Joint]] = [
        [.wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip],
        [.wrist, .indexMCP, .indexPIP, .indexDIP, .indexTip],
        [.indexMCP, .middleMCP, .middlePIP, .middleDIP, .middleTip],
        [.middleMCP, .ringMCP, .ringPIP, .ringDIP, .ringTip],
        [.ringMCP, .littleMCP, .littlePIP, .littleDIP, .littleTip],
        [.littleMCP, .wrist]
    ]

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0, aspect > 0 else { return }
        let width = min(bounds.width, bounds.height * aspect)
        let height = width / aspect
        let origin = CGPoint(x: bounds.midX - width / 2, y: bounds.midY - height / 2)

        func position(_ point: CGPoint) -> CGPoint {
            CGPoint(x: origin.x + (1 - point.x) * width, y: origin.y + point.y * height)
        }

        let color = active ? NSColor(calibratedRed: 0.39, green: 1, blue: 0.78, alpha: 1) : .white
        if let pose { drawHand(pose, color: color, position: position) }
        if let secondary { drawHand(secondary, color: color, position: position) }
        if let practice { drawPractice(practice, color: color) }
    }

    private func drawPractice(_ board: PracticeBoard, color: NSColor) {
        func position(_ point: CGPoint) -> CGPoint {
            CGPoint(x: bounds.minX + point.x * bounds.width, y: bounds.maxY - point.y * bounds.height)
        }
        func circle(_ center: CGPoint, radius: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius,
                                       width: radius * 2, height: radius * 2))
        }
        let target = circle(position(board.target), radius: bounds.height * 0.068)
        NSColor.black.withAlphaComponent(0.62).setFill()
        target.fill()
        (board.onTarget ? color : NSColor.white).setStroke()
        target.lineWidth = 2
        target.stroke()

        let cursor = circle(position(board.cursor), radius: board.dragging ? 9 : 6)
        (board.dragging ? NSColor.systemOrange : NSColor.systemMint).setFill()
        cursor.fill()
        NSColor.black.setStroke()
        cursor.lineWidth = 1.5
        cursor.stroke()

        let rail = CGRect(x: bounds.maxX - 14, y: bounds.midY - 55, width: 5, height: 110)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: rail, xRadius: 2.5, yRadius: 2.5).fill()
        NSColor.white.setFill()
        let indicator = CGRect(x: rail.minX, y: rail.maxY - board.scrollPosition * rail.height - 5,
                               width: rail.width, height: 10)
        NSBezierPath(roundedRect: indicator, xRadius: 2.5, yRadius: 2.5).fill()
    }

    private func drawHand(_ pose: HandPose, color: NSColor, position: (CGPoint) -> CGPoint) {
        color.withAlphaComponent(0.85).setStroke()
        let outline = NSBezierPath()
        outline.lineWidth = 2
        outline.lineCapStyle = .round
        for chain in Self.chains {
            for (a, b) in zip(chain, chain.dropFirst()) {
                guard let start = pose.points[a], let end = pose.points[b] else { continue }
                outline.move(to: position(start))
                outline.line(to: position(end))
            }
        }
        outline.stroke()

        color.setFill()
        for (joint, point) in pose.points {
            let center = position(point)
            let radius: CGFloat = joint == .indexTip || joint == .thumbTip || joint == .middleTip ? 3.5 : 2.2
            NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius,
                                       width: radius * 2, height: radius * 2)).fill()
        }
    }
}
