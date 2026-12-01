import AppKit
import CoreGraphics

final class TrackpadApp: NSObject, NSApplicationDelegate {
    private let camera = Camera()
    private let pointer = Pointer()
    private var tracker = GestureTracker()
    private var zoom = TwoHandZoom()
    private var calibration: PinchCalibration?
    private var pinchThreshold: CGFloat = 0.25
    private var practice: PracticeBoard?
    private lazy var preview = Preview(session: camera.session)
    private let statusLabel = NSTextField(wrappingLabelWithString: "Starting camera…")
    private let permissionButton = NSButton(title: "Accessibility Settings", target: nil, action: nil)
    private let pauseButton = NSButton(title: "Pause Controls", target: nil, action: nil)
    private let practiceButton = NSButton(title: "Practice", target: nil, action: nil)
    private let calibrationButton = NSButton(title: "Calibrate Pinch", target: nil, action: nil)
    private let speedSlider = NSSlider(value: 0.85, minValue: 0.4, maxValue: 2, target: nil, action: nil)
    private let speedValue = NSTextField(labelWithString: "1.0×")
    private var window: NSWindow?
    private var timer: Timer?
    private var cameraStatus = Camera.Status.starting
    private var canPost = false
    private var paused = false
    private var lastFrame: Camera.Frame?
    private var lastPose: (pose: HandPose, time: TimeInterval)?
    private var cameraStartedAt: TimeInterval = 0
    private var lastCheck: TimeInterval = -.infinity
    private var feedback: (message: String, expires: TimeInterval)?
    private let terminalSession: String? = {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--terminal-session"), args.indices.contains(flag + 1) else {
            return nil
        }
        return args[flag + 1]
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let terminalSession, !FileManager.default.fileExists(atPath: terminalSession) {
            NSApp.terminate(nil)
            return
        }
        let defaults = UserDefaults.standard
        if let speed = defaults.object(forKey: "pointerSpeed") as? Double, (0.4...2).contains(speed) {
            speedSlider.doubleValue = speed
        }
        pointer.speedMultiplier = speedSlider.doubleValue
        if let threshold = defaults.object(forKey: "indexPinchThreshold") as? Double, (0.13...0.29).contains(threshold) {
            pinchThreshold = threshold
        }
        updateSpeedLabel()
        makeMenu()
        makeWindow()
        camera.statusChanged = { [weak self] status in
            guard let self else { return }
            self.cameraStatus = status
            if status == .running {
                self.cameraStartedAt = ProcessInfo.processInfo.systemUptime
                self.preview.mirrorVideo()
            }
        }
        camera.frameReceived = { [weak self] frame in self?.receive(frame) }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        camera.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        pointer.reset()
        camera.stop()
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastCheck >= 0.25 {
            lastCheck = now
            if let terminalSession, !FileManager.default.fileExists(atPath: terminalSession) {
                NSApp.terminate(nil)
                return
            }
            let allowed = CGPreflightPostEventAccess()
            if canPost != allowed {
                canPost = allowed
                resetControls()
            }
        }

        if let frame = lastFrame, now - frame.receivedAt >= 0.27 {
            lastFrame = nil
            lastPose = nil
            resetControls()
            preview.update(nil, aspect: frame.aspect, active: false)
        }
        if controlsActive {
            if practice != nil {
                if practice?.advance(at: now) == true { preview.showPractice(practice) }
            } else {
                pointer.advanceMomentum(at: now)
            }
        }
        updateStatus(at: now)
    }

    private var controlsActive: Bool {
        calibration == nil && cameraStatus == .running && (practice != nil || (canPost && !paused))
    }

    private func receive(_ frame: Camera.Frame) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - frame.receivedAt <= 0.20, frame.time > (lastFrame?.time ?? -.infinity) else { return }
        lastFrame = frame
        if let pose = frame.pose { lastPose = (pose, frame.time) }
        if let lastPose, frame.time - lastPose.time > 0.11 { self.lastPose = nil }
        if calibration != nil {
            if let threshold = calibration?.update(ratio: frame.pose?.indexPinchRatio, at: frame.time) {
                pinchThreshold = threshold
                UserDefaults.standard.set(Double(threshold), forKey: "indexPinchThreshold")
                endCalibration()
                feedback = ("Pinch calibration saved", now + 1.4)
            }
        } else if controlsActive {
            let wasZooming = zoom.isTracking
            let zoomResult = zoom.update(primary: tracker.dragging ? nil : frame.pose, secondary: frame.secondaryPose,
                                         threshold: pinchThreshold, at: frame.time)
            if zoomResult.consumesFrame {
                if !wasZooming { perform(tracker.reset() + [.stopScrollMomentum], at: now) }
                if let step = zoomResult.step { perform([step], at: now) }
            } else {
                let sample = frame.pose?.classify(holding: tracker.gesture, pinchThreshold: pinchThreshold)
                perform(tracker.update(sample, at: frame.time), at: now)
            }
        }
        preview.update(lastPose?.pose, secondary: zoom.isTracking ? frame.secondaryPose : nil,
                       aspect: frame.aspect, active: controlsActive && (tracker.gesture != .rest || zoom.isTracking))
    }

    private func resetControls() {
        _ = tracker.reset()
        zoom = TwoHandZoom()
        pointer.reset()
        practice?.resetMotion()
        preview.showPractice(practice)
        feedback = nil
    }

    private func perform(_ actions: [PointerAction], at now: TimeInterval) {
        if practice != nil {
            for action in actions {
                if let message = practice?.handle(action, at: now, speed: pointer.speedMultiplier) {
                    feedback = (message, now + 0.85)
                }
            }
            if !actions.isEmpty { preview.showPractice(practice) }
            return
        }
        for action in actions {
            let sent = pointer.perform(action, at: now)
            switch action {
            case .leftClick: feedback = ("Clicked", now + 0.40)
            case .rightClick: feedback = ("Right-clicked", now + 0.40)
            case .back, .forward:
                let label = action == .back ? "Back" : "Forward"
                feedback = (sent ? label : "Back and Forward work in browsers and Finder", now + 0.7)
            case .zoomIn, .zoomOut: break
            case .switchApp:
                feedback = (sent ? "Switching app" : "Open another app to switch", now + 0.6)
            case .press: feedback = nil
            case .release, .move, .scroll, .scrollMomentum, .stopScrollMomentum: break
            }
        }
    }

    private func updateStatus(at now: TimeInterval) {
        var permissionTitle: String?
        let message: String
        switch cameraStatus {
        case .starting:
            message = "Allow camera access when macOS asks."
        case .denied:
            message = "Allow Virtual Trackpad in Camera settings, then reopen it."
            permissionTitle = "Camera Settings"
        case .failed(let reason):
            message = reason
        case .running:
            if let calibration {
                message = calibration.prompt
            } else if !canPost && practice == nil {
                message = "Allow Virtual Trackpad in Accessibility to control the pointer."
                permissionTitle = "Accessibility Settings"
            } else if lastFrame == nil, now - cameraStartedAt > 1.0 {
                message = "Waiting for camera frames…"
            } else if let feedback, feedback.expires > now {
                message = feedback.message
            } else if paused && practice == nil {
                message = "Controls paused"
            } else if pointer.isCoasting {
                message = "Scroll momentum"
            } else if zoom.isTracking {
                message = practice != nil || pointer.supportsZoom
                    ? "Zoom · keep both pinches held and move your hands"
                    : "Zoom works in supported browsers and Preview"
            } else if lastPose == nil {
                message = "Show one hand in the preview."
            } else if tracker.dragging {
                message = "Dragging · open the pinch to drop"
            } else {
                switch tracker.gesture {
                case .rest: message = "Hand detected · point with a relaxed index finger"
                case .point: message = practice == nil ? "Moving pointer" : "Aim the dot at the circle and pinch to click"
                case .leftPinch: message = "Pinching · release to click or hold to drag"
                case .rightPinch: message = "Release to right-click"
                case .backPinch: message = "Release to go back"
                case .forwardPinch: message = "Release to go forward"
                case .scroll: message = "Scrolling"
                case .appSwipe: message = "Three fingers ready · flick left or right to switch apps"
                }
            }
        }
        if statusLabel.stringValue != message { statusLabel.stringValue = message }
        if let permissionTitle, permissionButton.title != permissionTitle { permissionButton.title = permissionTitle }
        let hidePermission = permissionTitle == nil
        if permissionButton.isHidden != hidePermission { permissionButton.isHidden = hidePermission }
        let canPause = canPost && cameraStatus == .running && calibration == nil && practice == nil
        if pauseButton.isEnabled != canPause { pauseButton.isEnabled = canPause }
        let canCalibrate = cameraStatus == .running && practice == nil
        if calibrationButton.isEnabled != canCalibrate { calibrationButton.isEnabled = canCalibrate }
        let canPractice = cameraStatus == .running && calibration == nil
        if practiceButton.isEnabled != canPractice { practiceButton.isEnabled = canPractice }
    }

    @objc private func togglePause() {
        paused.toggle()
        resetControls()
        pauseButton.title = paused ? "Resume Controls" : "Pause Controls"
    }

    @objc private func togglePractice() {
        practice = practice == nil ? PracticeBoard() : nil
        resetControls()
        let isPracticing = practice != nil
        practiceButton.title = isPracticing ? "Exit Practice" : "Practice"
        if isPracticing {
            feedback = ("Practice · move the dot and pinch to hit the circle", ProcessInfo.processInfo.systemUptime + 2.5)
        }
    }

    @objc private func toggleCalibration() {
        if calibration == nil {
            resetControls()
            calibration = PinchCalibration()
            calibrationButton.title = "Cancel Calibration"
        } else {
            endCalibration()
        }
    }

    private func endCalibration() {
        calibration = nil
        calibrationButton.title = "Calibrate Pinch"
        resetControls()
    }

    @objc private func changeSpeed() {
        pointer.speedMultiplier = speedSlider.doubleValue
        UserDefaults.standard.set(speedSlider.doubleValue, forKey: "pointerSpeed")
        updateSpeedLabel()
    }

    private func updateSpeedLabel() {
        speedValue.stringValue = String(format: "%.1f×", speedSlider.doubleValue)
    }

    @objc private func showPermissionSettings() {
        let pane: String
        if cameraStatus == .denied {
            pane = "Privacy_Camera"
        } else {
            if CGRequestPostEventAccess() { return }
            pane = "Privacy_Accessibility"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func makeMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Virtual Trackpad", action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApp.mainMenu = menu
    }

    private func makeWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 660),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Virtual Trackpad"
        window.isReleasedWhenClosed = false
        window.center()

        let content = NSView()
        window.contentView = content
        let header = label("Virtual Trackpad", size: 25, weight: .bold)
        pauseButton.target = self
        pauseButton.action = #selector(togglePause)
        pauseButton.isEnabled = false
        practiceButton.target = self
        practiceButton.action = #selector(togglePractice)
        practiceButton.isEnabled = false
        let headerRow = row([header, NSView(), practiceButton, pauseButton])

        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.maximumNumberOfLines = 2
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        permissionButton.target = self
        permissionButton.action = #selector(showPermissionSettings)
        permissionButton.isHidden = true
        let statusRow = row([statusLabel, permissionButton])
        speedSlider.target = self
        speedSlider.action = #selector(changeSpeed)
        speedSlider.isContinuous = true
        speedSlider.setAccessibilityLabel("Pointer speed")
        speedSlider.widthAnchor.constraint(equalToConstant: 150).isActive = true
        speedValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        speedValue.widthAnchor.constraint(equalToConstant: 35).isActive = true
        calibrationButton.target = self
        calibrationButton.action = #selector(toggleCalibration)
        calibrationButton.isEnabled = false
        let controlsRow = row([label("Pointer speed", size: 12, weight: .medium), speedSlider, speedValue,
                               NSView(), calibrationButton], spacing: 10)

        let guideHeader = label("Gestures", size: 15, weight: .semibold)
        let guide = row([
            guideColumn([("Move", "Point with a relaxed index finger"),
                         ("Click", "Touch thumb + index, then release"),
                         ("Drag", "Hold thumb + index, then move"),
                         ("Scroll", "Move or flick index + middle"),
                         ("Switch app", "Flick index, middle and ring sideways")]),
            guideColumn([("Right-click", "Quickly pinch thumb + middle"),
                         ("Back", "Raise index + middle, pinch thumb + ring"),
                         ("Forward", "Raise index + middle, pinch thumb + pinky"),
                         ("Zoom", "Pinch with both hands and move them")])
        ], spacing: 20)
        guide.alignment = .top
        guide.distribution = .fillEqually

        let footer = label("Face your palm toward the camera. Open your hand to reposition without moving the pointer.", size: 11,
                           color: .secondaryLabelColor)
        let stack = NSStackView(views: [headerRow, preview, statusRow, controlsRow, guideHeader, guide, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(16, after: headerRow)
        stack.setCustomSpacing(16, after: controlsRow)
        stack.setCustomSpacing(8, after: guideHeader)
        stack.setCustomSpacing(16, after: guide)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        for view in [headerRow, preview, statusRow, controlsRow, guide] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -14),
            statusRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
            preview.heightAnchor.constraint(equalToConstant: 325)
        ])
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        return label
    }

    private func row(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    private func guideColumn(_ items: [(String, String)]) -> NSStackView {
        let rows = items.map { title, description in
            let title = label(title, size: 12, weight: .semibold)
            title.widthAnchor.constraint(equalToConstant: 72).isActive = true
            let details = label(description, size: 12, color: .secondaryLabelColor)
            return row([title, details], spacing: 4)
        }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }
}

let app = NSApplication.shared
let trackpad = TrackpadApp()
app.setActivationPolicy(.regular)
app.delegate = trackpad
app.run()
