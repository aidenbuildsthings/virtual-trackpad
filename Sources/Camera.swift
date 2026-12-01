import AVFoundation
import CoreGraphics
import Foundation
import Vision

final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    struct Frame {
        let pose: HandPose?
        let secondaryPose: HandPose?
        let aspect: CGFloat
        let time: TimeInterval
        let receivedAt: TimeInterval
    }

    enum Status: Equatable {
        case starting, denied, running, failed(String)
    }

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "vtp.camera")
    private let visionQueue = DispatchQueue(label: "vtp.vision", qos: .userInteractive)
    private let request = VNDetectHumanHandPoseRequest()
    private let sequence = VNSequenceRequestHandler()
    private var handSelection = HandSelection()
    private var landmarks = HandLandmarkFilter()
    private let output = AVCaptureVideoDataOutput()
    private let lock = NSLock()
    private var latestFrame: Frame?
    private var configured = false
    private var stopped = false
    var statusChanged: ((Status) -> Void)?
    var frameReceived: ((Frame) -> Void)?

    override init() {
        super.init()
        request.maximumHandCount = 2
    }

    func start() {
        publish(.starting)
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    self?.startSession()
                } else {
                    self?.publish(.denied)
                }
            }
        default:
            publish(.denied)
        }
    }

    func stop() {
        sessionQueue.async { [self] in
            stopped = true
            if session.isRunning { session.stopRunning() }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let receivedAt = ProcessInfo.processInfo.systemUptime
        let time = captureTime(sampleBuffer, receivedAt: receivedAt)
        let aspect = CGFloat(CVPixelBufferGetWidth(buffer)) / CGFloat(CVPixelBufferGetHeight(buffer))
        let candidates: [ObservedHand]
        do {
            try sequence.perform([request], on: buffer, orientation: .up)
            candidates = (request.results ?? []).compactMap { ObservedHand($0, aspect: aspect) }
        } catch {
            candidates = []
        }

        let selected = handSelection.select(candidates, at: time)
        if selected?.continuing == false { landmarks.reset() }
        let pose = selected.map {
            landmarks.update(points: $0.hand.points, confidence: $0.hand.confidences,
                             aspect: aspect, at: time)
        }
        let secondary = selected?.other.map { HandPose(points: $0.points, aspect: aspect, confidence: $0.confidences) }
        publish(Frame(pose: pose, secondaryPose: secondary, aspect: aspect,
                      time: time, receivedAt: receivedAt))
    }

    private func captureTime(_ sample: CMSampleBuffer, receivedAt: TimeInterval) -> TimeInterval {
        guard let clock = session.synchronizationClock else { return receivedAt }
        // Sample PTS is in the session clock's timebase. Map its age onto system uptime.
        let age = CMTimeSubtract(CMClockGetTime(clock), sample.presentationTimeStamp).seconds
        return age.isFinite && (0...1).contains(age) ? receivedAt - age : receivedAt
    }

    private func startSession() {
        sessionQueue.async { [self] in
            guard !stopped else { return }
            do {
                if !configured { try configure() }
                if !session.isRunning { session.startRunning() }
                publish(session.isRunning ? .running : .failed("The camera couldn’t start."))
            } catch {
                publish(.failed(error.localizedDescription))
            }
        }
    }

    private func configure() throws {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
                ?? AVCaptureDevice.default(for: .video) else {
            throw CameraError.noDevice
        }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { throw CameraError.configuration }
        session.addInput(input)
        for preset in [AVCaptureSession.Preset.hd1280x720, .vga640x480] where session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
            break
        }
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: visionQueue)
        guard session.canAddOutput(output) else {
            session.removeInput(input)
            throw CameraError.configuration
        }
        session.addOutput(output)
        // Vision accepts the camera's native bi-planar YUV formats without a BGRA conversion.
        let native = CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription)
        let yuvFormats = [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        if yuvFormats.contains(native), output.availableVideoPixelFormatTypes.contains(native) {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: native]
        }
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        configured = true
    }

    private func publish(_ status: Status) {
        DispatchQueue.main.async { [weak self] in self?.statusChanged?(status) }
    }

    private func publish(_ frame: Frame) {
        lock.lock()
        let needsDelivery = latestFrame == nil
        latestFrame = frame
        lock.unlock()
        guard needsDelivery else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let frame = self.latestFrame
            self.latestFrame = nil
            self.lock.unlock()
            if let frame { self.frameReceived?(frame) }
        }
    }
}

struct ObservedHand {
    let points: [HandPose.Joint: CGPoint]
    let confidences: [HandPose.Joint: Float]
    let chirality: VNChirality
    // All matching distances are measured in units of image height.
    let center: CGPoint
    let palmSize: CGFloat
    let acquisitionScore: CGFloat

    init?(_ observation: VNHumanHandPoseObservation, aspect: CGFloat) {
        guard let recognized = try? observation.recognizedPoints(.all) else { return nil }
        let valid = recognized.filter { $0.value.confidence >= 0.20 }
        self.init(points: valid.mapValues(\.location), confidences: valid.mapValues(\.confidence),
                  chirality: observation.chirality, aspect: aspect)
    }

    init?(points: [HandPose.Joint: CGPoint], confidences: [HandPose.Joint: Float],
          chirality: VNChirality, aspect: CGFloat) {
        guard let wrist = points[.wrist], let knuckle = points[.middleMCP] ?? points[.indexMCP] else { return nil }
        let palmSize = hypot((knuckle.x - wrist.x) * aspect, knuckle.y - wrist.y)
        guard palmSize > 0.03 else { return nil }
        self.points = points
        self.confidences = confidences
        self.chirality = chirality
        self.center = CGPoint(x: (wrist.x + knuckle.x) * aspect / 2, y: (wrist.y + knuckle.y) / 2)
        self.palmSize = palmSize
        self.acquisitionScore = palmSize * (0.5 + 0.5 * CGFloat(confidences.values.reduce(0, +)) / 21)
    }
}

struct HandSelection {
    private var last: (hand: ObservedHand, time: TimeInterval)?

    mutating func select(_ hands: [ObservedHand], at time: TimeInterval)
        -> (hand: ObservedHand, other: ObservedHand?, continuing: Bool)? {
        let index: Int
        let continuing: Bool
        if let last, time >= last.time, time - last.time < 0.32 {
            let previous = last.hand
            let travel = 0.07 + previous.palmSize * 0.35 + 1.4 * min(time - last.time, 0.14)
            var bestIndex: Int?
            var lowestCost = CGFloat.infinity
            for (i, hand) in hands.enumerated() {
                let matchesSide = hand.chirality == previous.chirality
                let distance = hypot(hand.center.x - previous.center.x, hand.center.y - previous.center.y)
                let scaleChange = abs(log(hand.palmSize / previous.palmSize))
                let possibleChiralityGlitch = hands.count == 1 && distance < 0.04 && scaleChange < 0.22
                guard matchesSide || hand.chirality == .unknown || previous.chirality == .unknown
                        || possibleChiralityGlitch else { continue }
                guard distance <= travel, scaleChange < 0.75 else { continue }
                let cost = distance / travel + 0.40 * scaleChange + (matchesSide ? 0 : 0.12)
                if cost < lowestCost {
                    bestIndex = i
                    lowestCost = cost
                }
            }
            guard let bestIndex else { return nil }
            index = bestIndex
            continuing = true
        } else {
            guard let bestIndex = hands.indices.max(by: { hands[$0].acquisitionScore < hands[$1].acquisitionScore })
                else { return nil }
            index = bestIndex
            continuing = false
        }
        last = (hands[index], time)
        let other = hands.indices.first { $0 != index }.map { hands[$0] }
        return (hands[index], other, continuing)
    }
}

private enum CameraError: LocalizedError {
    case noDevice, configuration

    var errorDescription: String? {
        switch self {
        case .noDevice: return "No camera found. Connect a camera and reopen Virtual Trackpad."
        case .configuration: return "The camera can’t provide video for hand tracking."
        }
    }
}
