import AppKit
import ScreenCaptureKit
import CoreMedia

private func log(_ text: String) { FileHandle.standardError.write(Data(("prompts: " + text + "\n").utf8)) }

@MainActor final class Keycaps: NSView {
    var mask = 0 {
        didSet { if oldValue != mask { needsDisplay = true } }
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill(using: .copy)
        let s = bounds.height / 128
        for (index, row) in Tiles.rows.enumerated() where mask & (1 << index) != 0 {
            let key = String(index + 3)
            let tile = NSRect(x: 3*s, y: (115-CGFloat(row))*s, width: 26*s, height: 26*s)
            NSColor(white: 0.085, alpha: 1).setFill()
            NSBezierPath(roundedRect: tile, xRadius: 2*s, yRadius: 2*s).fill()
            let color = mask == Tiles.all ? NSColor(white: 0.97, alpha: 1)
                : NSColor(srgbRed: 0.22, green: 0.84, blue: 0.91, alpha: 1)
            color.setFill()
            NSBezierPath(roundedRect: tile.insetBy(dx:s, dy:s), xRadius: 2*s, yRadius: 2*s).fill()
            let attributes: [NSAttributedString.Key:Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 18*s, weight: .bold),
                .foregroundColor: NSColor(white:0.05, alpha:1)
            ]
            let size = (key as NSString).size(withAttributes: attributes)
            (key as NSString).draw(at: NSPoint(x: tile.midX - size.width/2, y: tile.midY - size.height/2), withAttributes: attributes)
        }
    }
}

final class Frames: NSObject, SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("stream ended: \(error.localizedDescription)")
        Task { @MainActor in
            if stream === Prompts.stream {
                Prompts.recordFailure(reason: error.localizedDescription)
            }
        }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let image = sampleBuffer.imageBuffer,
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetWidth(image) == 32, CVPixelBufferGetHeight(image) == 128,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) else { return }
        let mask = Tiles.mask(bytes, stride: CVPixelBufferGetBytesPerRow(image))
        MainActor.assumeIsolated {
            if stream === Prompts.stream { Prompts.receive(mask) }
        } // registered on DispatchQueue.main
    }
}

@main @MainActor enum Prompts {
    static var pid: pid_t = 0
    static var stream: SCStream?
    static let frames = Frames()
    static var panel: NSPanel?
    static var lastMatch: TimeInterval = 0
    static var dialogue = DialogueState()
    static var target: CGWindowID = 0
    static var area: CGRect = .zero
    static var checking = false
    static var lastScan: TimeInterval = -10
    static var consecutiveFailures = 0
    static let maxConsecutiveFailures = 5
    static var retryNotBefore: TimeInterval = 0
    static var firstFrameAt: TimeInterval = 0
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    static var active: Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        return app.processIdentifier == pid && app.localizedName?.lowercased().hasPrefix("wine") == true
    }
    static func present(_ yes: Bool) {
        guard let panel, panel.isVisible != yes else { return }
        if yes { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
        log(yes ? "three tiles matched" : "hidden")
    }
    static func receive(_ mask: Int) {
        if firstFrameAt == 0 {
            firstFrameAt = now
        } else if now - firstFrameAt >= 5.0 {
            consecutiveFailures = 0
        }
        let visible = dialogue.observe(active ? mask : 0, at: now)
        (panel?.contentView as? Keycaps)?.mask = visible
        lastMatch = visible != 0 ? now : 0
        refresh()
    }
    static func validWindow() -> Bool {
        guard area == NSScreen.screens.first?.frame, area.origin == .zero else { return false }
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, target) as? [[String:Any]]
        guard let win = info?.first, win[kCGWindowIsOnscreen as String] as? Bool == true,
              win[kCGWindowOwnerPID as String] as? pid_t == pid,
              let bounds = win[kCGWindowBounds as String] as? NSDictionary,
              CGRect(dictionaryRepresentation: bounds) == area else { return false }
        return true
    }
    static func refresh() {
        present(active && lastMatch > 0 && now - lastMatch < 0.65 && validWindow())
    }
    static func detach() {
        dialogue = DialogueState()
        lastMatch = 0
        firstFrameAt = 0
        present(false)
        panel = nil
        guard let previous = stream else { return }
        stream = nil
        Task { try? await previous.stopCapture() }
    }
    static func recordFailure(reason: String) {
        detach()
        consecutiveFailures += 1
        if consecutiveFailures >= maxConsecutiveFailures || !CGPreflightScreenCaptureAccess() {
            log("capture unavailable after \(consecutiveFailures) attempts: \(reason)")
            exit(1)
        }
        let delay = min(8.0, 0.5 * Double(1 << (consecutiveFailures - 1)))
        retryNotBefore = max(retryNotBefore, now + delay)
        log("capture failed (attempt \(consecutiveFailures)/\(maxConsecutiveFailures)), retrying in \(String(format: "%.1f", delay))s: \(reason)")
    }
    static func begin() async {
        defer { checking = false }
        do {
            guard active, let screen = NSScreen.screens.first,
                  screen.frame.origin == .zero, abs(screen.frame.width / screen.frame.height - 16/9) < 0.001 else { return }
            // A long splash screen can precede the fullscreen window. Avoid enumerating
            // the desktop with ScreenCaptureKit until this process actually fills it.
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String:Any]]
            guard windows?.contains(where: { row in
                guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                      let frame = row[kCGWindowBounds as String] as? NSDictionary else { return false }
                return CGRect(dictionaryRepresentation: frame) == screen.frame
            }) == true else { return }
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard active,
                  let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }),
                  display.frame == screen.frame else { return }
            let matches = content.windows.filter { $0.owningApplication?.processID == pid &&
                $0.isOnScreen && $0.frame == display.frame }
            guard matches.count == 1, let win = matches.first else { return }
            target = win.windowID
            area = win.frame
            let scale = area.width / 1920
            let crop = Tiles.crop.applying(CGAffineTransform(scaleX: scale, y: scale))
            let rect = CGRect(x: crop.minX, y: screen.frame.maxY - crop.maxY, width: crop.width, height: crop.height)
            let p = NSPanel(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.ignoresMouseEvents = true
            // Wine puts a fullscreen game one level above the status bar.
            p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.contentView = Keycaps(frame: CGRect(origin: .zero, size: rect.size))
            panel = p

            let filter = SCContentFilter(display: display, including: [win])
            filter.includeMenuBar = false
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = crop
            cfg.width = 32
            cfg.height = 128
            cfg.includeChildWindows = false
            cfg.showsCursor = false
            cfg.capturesAudio = false
            cfg.captureMicrophone = false
            cfg.queueDepth = 3
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 4)
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            let sc = SCStream(filter: filter, configuration: cfg, delegate: frames)
            stream = sc
            try sc.addStreamOutput(frames, type: .screen, sampleHandlerQueue: .main)
            try await sc.startCapture()
            guard active, validWindow() else { detach(); return }
            firstFrameAt = 0
            retryNotBefore = 0
            log("watching window \(target), 32x128 at 4 Hz")
        } catch {
            recordFailure(reason: error.localizedDescription)
        }
    }
    static func tick() {
        if kill(pid,0) != 0 { exit(0) }
        if !active && !checking && stream != nil { detach() }
        refresh()
        if now - lastScan >= 1 {
            lastScan = now
            guard CGPreflightScreenCaptureAccess() else { exit(0) }
            if stream != nil && !checking && !validWindow() { detach() }
            if stream == nil && !checking && active && now >= retryNotBefore {
                checking = true
                Task { await begin() }
            }
        }
    }
    static func main() {
        let args = CommandLine.arguments
        // Check ownership across Spaces, including minimized windows.
        // Startup recovery never needs screen capture or its permissions.
        if args.count == 3, args[1] == "--startup-window" {
            guard let id = pid_t(args[2]), id > 1, kill(id, 0) == 0,
                  let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String:Any]],
                  let state = MW4StartupWindow.status(windows, pid: id) else { exit(2) }
            print(state)
            return
        }
        guard args.count == 3, args[1] == "--pid", let id = pid_t(args[2]), id > 1 else {
            log("usage: prompts --pid <Wine window owner PID>")
            exit(2)
        }
        guard CGPreflightScreenCaptureAccess() else { log("access unavailable"); return }
        pid = id
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        _ = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { refresh() }
        }
        _ = Timer.scheduledTimer(withTimeInterval: 0.14, repeats:true) { _ in
            MainActor.assumeIsolated { tick() }
        }
        app.run()
    }
}
