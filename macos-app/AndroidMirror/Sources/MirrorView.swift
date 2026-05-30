import SwiftUI
import AppKit
import AVFoundation

/// Displays the live Android screen stream inside a realistic phone bezel,
/// matching the aesthetic of macOS iPhone Mirroring.
struct MirrorView: View {
    @ObservedObject var vm: MirrorViewModel

    // ── Bezel geometry (points) ───────────────────────────────────────────────
    private let side:    CGFloat = 13   // left / right frame thickness
    private let top:     CGFloat = 17   // top chin  (camera area)
    private let bottom:  CGFloat = 22   // bottom chin
    private let screenR: CGFloat = 38   // screen corner radius
    private let bodyR:   CGFloat = 50   // phone body corner radius

    private var screenAspect: CGFloat {
        guard vm.deviceHeight > 0 else { return 9.0 / 20.0 }
        return CGFloat(vm.deviceWidth) / CGFloat(vm.deviceHeight)
    }

    var body: some View {
        GeometryReader { geo in
            let sc = screenFit(in: geo.size)
            let pw = sc.width  + side * 2
            let ph = sc.height + top  + bottom

            ZStack {
                phoneBody(w: pw, h: ph)
                sideButtons(w: pw, h: ph)
                screen(size: sc)
                    // shift the screen rectangle up/down so it sits centered in
                    // the phone body (top chin is thinner than bottom chin).
                    .offset(y: (top - bottom) / 2)
            }
            .frame(width: pw, height: ph)
            .shadow(color: .black.opacity(0.55), radius: 28, x: 0, y: 12)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .padding(28)
        .frame(minWidth: 240, minHeight: 480)
    }

    // MARK: - Phone body

    @ViewBuilder
    private func phoneBody(w: CGFloat, h: CGFloat) -> some View {
        ZStack {
            // Chassis — dark anodised-aluminium gradient
            RoundedRectangle(cornerRadius: bodyR, style: .continuous)
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color(white: 0.20), location: 0.00),
                            .init(color: Color(white: 0.11), location: 0.50),
                            .init(color: Color(white: 0.17), location: 1.00),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            // Rim specular highlight — top-left catches "light"
            RoundedRectangle(cornerRadius: bodyR, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.30), location: 0.00),
                            .init(color: .white.opacity(0.08), location: 0.30),
                            .init(color: .white.opacity(0.14), location: 0.70),
                            .init(color: .white.opacity(0.05), location: 1.00),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )

            // Screen surround — slightly recessed dark bezel
            RoundedRectangle(cornerRadius: screenR + 4, style: .continuous)
                .fill(Color(white: 0.06))
                .padding(side - 3)

            // Screen opening
            RoundedRectangle(cornerRadius: screenR, style: .continuous)
                .fill(Color.black)
                .padding(side)
        }
        .frame(width: w, height: h)
    }

    // MARK: - Side buttons

    @ViewBuilder
    private func sideButtons(w: CGFloat, h: CGFloat) -> some View {
        ZStack {
            // Power — right side, upper area
            pill(width: 3.5, height: 52)
                .offset(x:  w / 2 - 1,   y: -h * 0.09)
            // Volume up — left side
            pill(width: 3.5, height: 36)
                .offset(x: -w / 2 + 1,   y: -h * 0.13)
            // Volume down — left side, just below
            pill(width: 3.5, height: 36)
                .offset(x: -w / 2 + 1,   y:  h * 0.01)
        }
    }

    private func pill(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color(white: 0.26), Color(white: 0.15)],
                    startPoint: .leading, endPoint: .trailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
            )
            .frame(width: width, height: height)
    }

    // MARK: - Screen content

    @ViewBuilder
    private func screen(size: CGSize) -> some View {
        ZStack {
            // Live video
            SampleBufferLayerView(vm: vm)
            // Input capture (tap / scroll / keyboard)
            InputOverlay(vm: vm)

            // Punch-hole front camera — centred at top
            VStack {
                Circle()
                    .fill(Color.black)
                    .frame(width: 10, height: 10)
                    .padding(.top, 14)
                Spacer()
            }
            .allowsHitTesting(false)

            // Navigation gesture bar at the bottom
            VStack {
                Spacer()
                Capsule()
                    .fill(Color.white.opacity(0.35))
                    .frame(width: 100, height: 4)
                    .padding(.bottom, 8)
            }
            .allowsHitTesting(false)

            // FPS badge — non-interactive, top-right corner
            if vm.framesPerSecond > 0 {
                VStack {
                    HStack {
                        Spacer()
                        Text("\(vm.framesPerSecond) fps")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.45))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    Spacer()
                }
                .padding(8)
                .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: screenR, style: .continuous))
    }

    // MARK: - Layout

    /// Largest screen that fits inside `available`, leaving room for the bezel + padding.
    private func screenFit(in available: CGSize) -> CGSize {
        let maxW = max(100, available.width  - side * 2 - 56)
        let maxH = max(200, available.height - top - bottom - 56)
        let w = min(maxW, maxH * screenAspect)
        return CGSize(width: w, height: w / screenAspect)
    }
}

// MARK: - AVSampleBufferDisplayLayer host view

struct SampleBufferLayerView: NSViewRepresentable {
    let vm: MirrorViewModel

    func makeNSView(context: Context) -> LayerBackedView {
        let view = LayerBackedView()
        view.wantsLayer = true

        let displayLayer = AVSampleBufferDisplayLayer()
        displayLayer.videoGravity = .resizeAspectFill
        view.layer?.addSublayer(displayLayer)
        view.displayLayer = displayLayer
        vm.displayLayer = displayLayer
        return view
    }

    func updateNSView(_ nsView: LayerBackedView, context: Context) {
        nsView.displayLayer?.frame = nsView.bounds
    }

    final class LayerBackedView: NSView {
        var displayLayer: AVSampleBufferDisplayLayer?
        override func layout() {
            super.layout()
            displayLayer?.frame = bounds
        }
    }
}

// MARK: - Input capture overlay (NSViewRepresentable)
//
// Handles tap, swipe, scroll wheel.
// Keyboard and right-click are captured by MirrorViewModel's global NSEvent monitors.

struct InputOverlay: NSViewRepresentable {
    let vm: MirrorViewModel

    func makeNSView(context: Context) -> InputNSView {
        let v = InputNSView()
        v.vm = vm
        return v
    }
    func updateNSView(_ nsView: InputNSView, context: Context) {}
}

// MARK: -

final class InputNSView: NSView {
    weak var vm: MirrorViewModel?
    private var dragStart: NSPoint?
    private var longPressTimer: Timer?
    private var longPressPoint: NSPoint?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let pt = event.locationInWindow
        dragStart    = pt
        longPressPoint = pt
        window?.makeFirstResponder(self)

        // Start a 500 ms long-press timer. If the finger hasn't moved > 8 pt
        // and mouseUp hasn't fired by then, treat it as a long press.
        longPressTimer?.invalidate()
        longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            guard let self, let origin = self.longPressPoint else { return }
            // Consume the pending tap — long press takes over.
            self.dragStart = nil
            self.longPressPoint = nil
            let n = self.normalize(origin)
            let vm = self.vm
            // Bridge into @MainActor so MirrorViewModel methods are called safely.
            Task { @MainActor in vm?.sendLongPress(normalizedX: n.x, normalizedY: n.y) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = longPressPoint else { return }
        let cur = event.locationInWindow
        let dx = cur.x - origin.x, dy = cur.y - origin.y
        if (dx * dx + dy * dy).squareRoot() >= 8 {
            // Finger moved — cancel long press, let mouseUp handle the swipe.
            cancelLongPress()
        }
    }

    override func mouseUp(with event: NSEvent) {
        cancelLongPress()
        guard let start = dragStart else { return }
        dragStart = nil
        let end  = event.locationInWindow
        let dx   = end.x - start.x, dy = end.y - start.y
        if (dx * dx + dy * dy).squareRoot() < 8 {
            let n = normalize(start)
            vm?.sendTap(normalizedX: n.x, normalizedY: n.y)
        } else {
            let ns = normalize(start), ne = normalize(end)
            vm?.sendSwipe(x1: ns.x, y1: ns.y, x2: ne.x, y2: ne.y)
        }
    }

    private func cancelLongPress() {
        longPressTimer?.invalidate()
        longPressTimer  = nil
        longPressPoint  = nil
    }

    // MARK: Scroll
    //
    // Mac natural scroll: scrollingDeltaY > 0 = two fingers moved UP = user wants to see
    // content ABOVE = Android needs a swipe DOWN (y increases, finger drags content down).
    // So y2 = y1 + dist where dist > 0 for "scroll up".
    //
    // To avoid clamping cutting the gesture short (e.g. cursor near the bottom when
    // scrolling up), we shift the start point so the full swipe always fits in [0, 1].

    override func scrollWheel(with event: NSEvent) {
        let raw = Double(event.scrollingDeltaY)
        let threshold = event.hasPreciseScrollingDeltas ? 1.5 : 0.5
        guard abs(raw) >= threshold else { return }

        let n = normalize(event.locationInWindow)
        let dist: Double = event.hasPreciseScrollingDeltas
            ? (raw / 200.0).clamped(to: -0.45...0.45)
            : (raw * 0.04).clamped(to: -0.45...0.45)
        guard abs(dist) > 0.01 else { return }

        // Clamp start so y1 + dist stays within [0, 1] with no shortening.
        let safeY: Double = dist > 0
            ? n.y.clamped(to: 0...(1.0 - dist))
            : n.y.clamped(to: (-dist)...1.0)
        vm?.sendSwipe(x1: n.x, y1: safeY, x2: n.x, y2: safeY + dist, durationMs: 200)
    }

    // MARK: Coordinates

    private func normalize(_ windowPoint: NSPoint) -> (x: Double, y: Double) {
        let p = convert(windowPoint, from: nil)
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return (0.5, 0.5) }
        return (
            x: Double(p.x / w).clamped(to: 0...1),
            y: Double((h - p.y) / h).clamped(to: 0...1)
        )
    }
}

// MARK: - Clamping

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
