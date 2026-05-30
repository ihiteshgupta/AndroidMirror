import Foundation
import Network
import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Combine
import os.log

private let mirrorLog = Logger(subsystem: "com.androidmirror.macos", category: "mirror")
private func mlog(_ msg: String) {
    mirrorLog.info("\(msg, privacy: .public)")
    // Also append to file for easy reading
    let line = msg + "\n"
    if let data = line.data(using: .utf8) {
        let fh = FileHandle(forWritingAtPath: "/tmp/mirror-debug.log")
            ?? { FileManager.default.createFile(atPath: "/tmp/mirror-debug.log", contents: nil); return FileHandle(forWritingAtPath: "/tmp/mirror-debug.log")! }()
        fh.seekToEndOfFile(); fh.write(data); fh.closeFile()
    }
}

@MainActor
final class MirrorViewModel: ObservableObject {
    @Published var discoveredDevices: [NWBrowser.Result] = []
    @Published var isConnected = false
    @Published var errorMessage: String?

    /// The mDNS service name of the currently (or last) connected device.
    @Published private(set) var connectedDeviceName: String?

    /// Frames decoded and displayed in the last second.
    @Published private(set) var framesPerSecond: Int = 0

    // Set by MirrorView so the decoder can enqueue frames.
    var displayLayer: AVSampleBufferDisplayLayer? {
        didSet { if displayLayer != nil { mlog("[Mirror] displayLayer assigned") } }
    }

    // Android device resolution — updated from SPS on every connect (actual encode size)
    @Published private(set) var deviceWidth: Int  = 1080
    @Published private(set) var deviceHeight: Int = 1920

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private let decoder = VideoToolboxDecoder()

    // Auto-reconnect state
    private var lastEndpoint: NWEndpoint?
    private var shouldAutoReconnect = false

    // FPS tracking
    private var frameCount = 0
    private var fpsTimer: Timer?

    // Keyboard monitor — captured app-wide so SwiftUI focus interception doesn't block it.
    private var keyEventMonitor: Any?

    // MARK: - Discovery

    func startBrowsing() {
        let params = NWParameters()
        params.includePeerToPeer = true

        browser = NWBrowser(for: .bonjourWithTXTRecord(type: MirrorPacket.serviceType, domain: nil), using: params)
        browser?.stateUpdateHandler = { [weak self] state in
            if case .failed(let err) = state {
                Task { @MainActor [weak self] in self?.errorMessage = err.localizedDescription }
            }
        }
        browser?.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in self?.discoveredDevices = Array(results) }
        }
        browser?.start(queue: .global(qos: .userInitiated))
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    // MARK: - Connection

    func connect(to result: NWBrowser.Result) {
        guard case let .service(name, type, domain, _) = result.endpoint else { return }
        let endpoint = NWEndpoint.service(name: name, type: type, domain: domain, interface: nil)
        connectedDeviceName = name
        lastEndpoint = endpoint
        shouldAutoReconnect = true
        stopBrowsing()
        startConnection(endpoint)
    }

    func disconnect() {
        // User-initiated disconnect: disable auto-reconnect.
        shouldAutoReconnect = false
        lastEndpoint = nil
        connectedDeviceName = nil
        tearDownConnection()
    }

    // MARK: - Internal connection management

    private func startConnection(_ endpoint: NWEndpoint) {
        // Disable Nagle's algorithm so small tap packets (67 bytes) are sent immediately
        // rather than being held waiting for ACKs from the high-volume video stream.
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true
        let conn = NWConnection(to: endpoint, using: params)
        connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isConnected = true
                    self.startFpsTimer()
                    self.startKeyMonitor()
                    self.receiveNextPacket()
                    mlog("[Mirror] connection ready")
                case .failed(let err):
                    mlog("[Mirror] connection failed: \(err)")
                    self.isConnected = false
                    self.stopFpsTimer()
                    self.scheduleReconnectIfNeeded()
                case .cancelled:
                    mlog("[Mirror] connection cancelled")
                    self.isConnected = false
                    self.stopFpsTimer()
                    self.scheduleReconnectIfNeeded()
                default: break
                }
            }
        }
        conn.start(queue: .global(qos: .userInteractive))
    }

    private func tearDownConnection() {
        connection?.cancel()
        connection = nil
        decoder.invalidate()
        isConnected = false
        stopFpsTimer()
        stopKeyMonitor()
        displayLayer?.flushAndRemoveImage()
    }

    private func scheduleReconnectIfNeeded() {
        guard shouldAutoReconnect, let endpoint = lastEndpoint, !isConnected else { return }
        mlog("[Mirror] scheduling reconnect in 2 s to \(endpoint)")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, self.shouldAutoReconnect, !self.isConnected else { return }
            mlog("[Mirror] attempting reconnect…")
            self.decoder.invalidate()
            self.startConnection(endpoint)
        }
    }

    // MARK: - FPS tracking

    private func startFpsTimer() {
        stopFpsTimer()
        fpsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.framesPerSecond = self.frameCount
                self.frameCount = 0
            }
        }
    }

    private func stopFpsTimer() {
        fpsTimer?.invalidate()
        fpsTimer = nil
        framesPerSecond = 0
        frameCount = 0
    }

    // MARK: - Keyboard monitor

    /// Install an app-level NSEvent monitor so keyboard events reach Android regardless
    /// of which SwiftUI view currently holds focus.
    private func startKeyMonitor() {
        guard keyEventMonitor == nil else { return }
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Extract scalar values before entering assumeIsolated so NSEvent
            // (non-Sendable) is never captured across the isolation boundary.
            let keyCode = event.keyCode
            let characters = event.characters
            var consumed = false
            // addLocalMonitorForEvents always fires on the main thread — safe to assume.
            MainActor.assumeIsolated { [weak self] in
                guard let self, self.isConnected else { return }
                consumed = true
                if let action = InputRouter.keyAction(for: keyCode) {
                    self.sendKeyAction(action)
                } else if let chars = characters {
                    for ch in chars where !ch.isNewline {
                        guard let v = ch.unicodeScalars.first?.value,
                              (v >= 0x20 && v != 0x7F) || v > 0x9F else { continue }
                        self.sendText(String(ch))
                    }
                }
            }
            return consumed ? nil : event  // nil = consume (no beep / menu shortcut)
        }
    }

    private func stopKeyMonitor() {
        if let m = keyEventMonitor { NSEvent.removeMonitor(m) }
        keyEventMonitor = nil
    }

    // MARK: - Packet receive loop

    private func receiveNextPacket() {
        guard let conn = connection else { return }
        // Read the 5-byte header off the main actor, then hop back
        conn.receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self] headerData, _, _, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let header = headerData, header.count == 5, error == nil else {
                    self.isConnected = false
                    return
                }
                let type   = header[0]
                let length = Int((UInt32(header[1]) << 24) | (UInt32(header[2]) << 16)
                               | (UInt32(header[3]) << 8)  |  UInt32(header[4]))
                mlog("[Mirror] pkt type=\(type) len=\(length)")
                guard length > 0, length < 10_000_000 else {
                    mlog("[Mirror] bad length \(length), disconnecting")
                    self.isConnected = false; return
                }
                self.receivePayload(type: type, length: length)
            }
        }
    }

    private func receivePayload(type: UInt8, length: Int) {
        guard let conn = connection else { return }
        conn.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] payload, _, _, _ in
            Task { @MainActor [weak self] in
                guard let self, let data = payload else { return }
                self.handlePacket(type: type, payload: data)
                self.receiveNextPacket()
            }
        }
    }

    private func handlePacket(type: UInt8, payload: Data) {
        switch type {
        case MirrorPacket.typeCodecConfig:
            mlog("[Mirror] codec config received, \(payload.count) bytes")
            // If the decoder is already configured and running, ignore duplicate
            // codec configs that Android sends when the encoder restarts mid-stream.
            if decoder.isConfigured {
                mlog("[Mirror] decoder already configured — skipping duplicate codec config")
                break
            }
            do {
                try decoder.configure(spsAndPps: payload)
                mlog("[Mirror] decoder configured OK")
                // Extract actual video dimensions from the format description so the
                // aspect ratio and coordinate mapping use the real encode size.
                if let dims = decoder.videoDimensions {
                    deviceWidth  = Int(dims.width)
                    deviceHeight = Int(dims.height)
                    mlog("[Mirror] video dimensions: \(deviceWidth)×\(deviceHeight)")
                }
                // Hop to MainActor so enqueueFrame accesses displayLayer safely.
                // VTDecompressionSession fires the callback on a background thread.
                decoder.onFrame = { [weak self] pixelBuffer, pts in
                    Task { @MainActor [weak self] in
                        self?.enqueueFrame(pixelBuffer, pts: pts)
                    }
                }
            } catch {
                mlog("[Mirror] decoder config FAILED: \(error)")
                errorMessage = "Decoder config failed: \(error)"
            }

        case MirrorPacket.typeVideoFrame:
            decoder.decode(nalData: payload)

        default:
            mlog("[Mirror] unknown packet type \(type)")
            break
        }
    }

    // MARK: - Display

    private func enqueueFrame(_ pixelBuffer: CVImageBuffer, pts: CMTime) {
        guard let layer = displayLayer else {
            mlog("[Mirror] enqueueFrame: displayLayer is nil, dropping frame")
            return
        }

        var sampleBuffer: CMSampleBuffer?
        var formatDesc: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDesc
        )
        guard let desc = formatDesc else {
            mlog("[Mirror] enqueueFrame: formatDesc failed")
            return
        }

        // Use host clock time so the layer (which compares against host clock) shows the frame immediately.
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        var timingInfo = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: now,
            decodeTimeStamp: .invalid
        )
        CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: desc,
            sampleTiming: &timingInfo,
            sampleBufferOut: &sampleBuffer
        )

        guard let sample = sampleBuffer else {
            mlog("[Mirror] enqueueFrame: sampleBuffer creation failed")
            return
        }

        // Already on MainActor (caller hops via Task { @MainActor }).
        if layer.status == .failed {
            mlog("[Mirror] layer failed, flushing")
            layer.flush()
        }
        layer.enqueue(sample)
        frameCount += 1
    }

    // MARK: - Input forwarding

    /// Send a tap at normalized coordinates (0.0–1.0) to Android.
    func sendTap(normalizedX: Double, normalizedY: Double) {
        let json: [String: Any] = ["type": "tap", "x": normalizedX, "y": normalizedY]
        sendInputEvent(json)
    }

    /// Send a long press (touch-and-hold) at normalized coordinates to Android.
    func sendLongPress(normalizedX: Double, normalizedY: Double) {
        let json: [String: Any] = ["type": "longpress", "x": normalizedX, "y": normalizedY]
        sendInputEvent(json)
    }

    /// Send a swipe at normalized coordinates to Android.
    func sendSwipe(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int = 300) {
        let json: [String: Any] = ["type": "swipe", "x1": x1, "y1": y1, "x2": x2, "y2": y2, "duration": durationMs]
        sendInputEvent(json)
    }

    /// Send a named key action (back, home, enter, backspace, dpad_*) to Android.
    func sendKeyAction(_ action: String) {
        sendInputEvent(["type": "key", "action": action])
    }

    /// Send a printable character to the focused text field on Android.
    func sendText(_ char: String) {
        sendInputEvent(["type": "text", "char": char])
    }

    private func sendInputEvent(_ json: [String: Any]) {
        guard let data = MirrorPacket.makeInputPacket(json) else {
            mlog("[Input] makeInputPacket failed")
            return
        }
        guard let conn = connection else {
            mlog("[Input] connection is nil — not sending")
            return
        }
        mlog("[Input] sending \(data.count) bytes, conn=\(conn.state)")
        conn.send(content: data, completion: .contentProcessed { error in
            if let err = error {
                mlog("[Input] send FAILED: \(err)")
            } else {
                mlog("[Input] send OK")
            }
        })
    }
}
