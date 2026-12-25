import SwiftUI
import UIKit

/// The trackpad page's surface: one rounded rectangle in the key pad's
/// footprint, so the page keeps its shape when swiping between the two.
struct TrackpadControl: View {
    /// Landscape: sized from the granted space, as the key pad is.
    let isCompact: Bool
    var sizeScale: CGFloat = 1
    /// False when paged away or under a sheet: a drag in progress lets go.
    var isVisible = true
    @EnvironmentObject var controller: AppController
    @StateObject private var pointer = RemotePointer()
    @StateObject private var stream = StreamingPointer()
    @State private var isTouching = false
    /// As the Mac's own trackpad is set, asked each time the page shows.
    @State private var threeFingerDrags = false
    @ObservedObject private var preferences = UserPreferences.shared

    private static let cornerRadius: CGFloat = 30

    var body: some View {
        sized
            // Up before the first touch, so it isn't spent starting the
            // Mac's process; gone when the page is, so nothing runs there.
            .onAppear { if isVisible { becameVisible() } }
            .onChange(of: isVisible) { _, visible in
                if visible { becameVisible() } else { stream.close() }
            }
            // A new connection has new interpreters, and the stream may work
            // where the last one's didn't.
            .onChange(of: controller.connectionGeneration) {
                pointer.connectionChanged()
                if isVisible { becameVisible() }
            }
            .onDisappear { stream.close() }
    }

    @ViewBuilder
    private var sized: some View {
        if isCompact {
            GeometryReader { proxy in
                let size = Self.compactSize(in: proxy.size)
                surface(sideBand: Self.sideBand(for: size, in: proxy.size))
                    .frame(width: size.width, height: size.height)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        } else {
            GeometryReader { proxy in
                let size = Self.stackedSize(in: proxy.size, scale: sizeScale)
                surface(sideBand: Self.sideBand(for: size, in: proxy.size))
                    .frame(width: size.width, height: size.height)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            // As the key pad: no taller than its full size, so portrait can
            // centre a surface of real height; shorter when that is all the
            // page has.
            .frame(idealHeight: fullStackedHeight, maxHeight: fullStackedHeight)
        }
    }

    /// The second finger of a scroll often lands just off the surface, so
    /// touches are taken from this far beside it too (see
    /// `TrackpadTouchAdmission`). Short of the screen's edge, where the hand
    /// holding the phone rests.
    private static let maxSideBand: CGFloat = 44

    private static func sideBand(for surface: CGSize, in available: CGSize) -> CGFloat {
        min(maxSideBand, max(0, (available.width - surface.width) / 2))
    }

    private func surface(sideBand: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
            .fill(.tint.opacity(isTouching ? 0.20 : 0.15))
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .strokeBorder(.tint.opacity(0.05), lineWidth: 1)
            }
            .overlay {
                TrackpadSurface(
                    isEnabled: isVisible,
                    glowTint: UIColor(preferences.tintColorValue),
                    sideBand: sideBand,
                    cornerRadius: Self.cornerRadius,
                    threeFingerDrags: threeFingerDrags,
                    onOps: send,
                    onTouchingChanged: { isTouching = $0 }
                )
                .padding(.horizontal, -sideBand)
            }
            .animation(.easeOut(duration: 0.12), value: isTouching)
            .accessibilityElement()
            .accessibilityLabel("Trackpad")
            .accessibilityHint("Moves the pointer on your Mac. Drag to move, tap to click.")
            // Touches pass straight through only once VoiceOver has activated
            // it, so finding one's way around the screen can't move the Mac's
            // pointer or click. The actions cover clicking without looking.
            .accessibilityDirectTouch(options: .requiresActivation)
            .accessibilityAction(named: "Click") { send([.click(.left, count: 1)], at: CACurrentMediaTime()) }
            .accessibilityAction(named: "Double Click") {
                send([.click(.left, count: 1), .click(.left, count: 2)], at: CACurrentMediaTime())
            }
            .accessibilityAction(named: "Right Click") { send([.click(.right, count: 1)], at: CACurrentMediaTime()) }
    }

    private func becameVisible() {
        stream.prepare(via: openStream)
        controller.submitPointerScript(PointerScript.settingsCommand) { result in
            guard case .success(let output) = result else { return }
            threeFingerDrags = output.trimmingCharacters(in: .whitespacesAndNewlines) == PointerScript.threeFingerDragOutput
        }
    }

    /// Streamed where the transport can hold the Mac's replay process open
    /// (Fast); otherwise, or if it won't start, as commands (`RemotePointer`).
    private func send(_ ops: [PointerOp], at time: CFTimeInterval) {
        let controller = controller
        if !stream.send(ops, at: time, via: openStream) {
            pointer.send(ops, keepsState: controller.keepsJavaScriptState) { script, done in
                controller.submitPointerScript(script, completion: done)
            }
        }
    }

    private var openStream: StreamingPointer.Open {
        let controller = controller
        return { command, onLine, onClose in
            controller.openPointerStream(command: command, onLine: onLine, onClose: onClose)
        }
    }

    private var fullStackedHeight: CGFloat {
        Self.stackedSize(in: CGSize(width: CGFloat.infinity, height: .infinity), scale: sizeScale).height
    }

    /// The key pad's standard portrait footprint: 3 × 4 caps, 16pt apart, of
    /// 84pt each or as much of that as the space holds, down to 44pt.
    static func stackedSize(in available: CGSize, scale: CGFloat) -> CGSize {
        let spacing: CGFloat = 16
        let heightDriven = (available.height - 3 * spacing) / 4
        let widthDriven = (available.width - 2 * spacing) / 3
        let cap = min(max(44, min(heightDriven, widthDriven)), 84 * scale)
        return CGSize(width: 3 * cap + 2 * spacing, height: 4 * cap + 3 * spacing)
    }

    /// The key pad's landscape footprint: 4 × 3 caps, 14pt apart, each the
    /// largest the space holds within 44–100pt.
    private static func compactSize(in available: CGSize) -> CGSize {
        let spacing: CGFloat = 14
        let heightDriven = (available.height - 2 * spacing) / 3
        let widthDriven = (available.width - 3 * spacing) / 4
        let cap = min(max(44, min(heightDriven, widthDriven)), 100)
        return CGSize(width: 4 * cap + 3 * spacing, height: 3 * cap + 2 * spacing)
    }
}

/// Hosts the UIKit touch view: SwiftUI gestures can't follow several fingers
/// at once, nor keep the pager from taking a horizontal drag.
private struct TrackpadSurface: UIViewRepresentable {
    let isEnabled: Bool
    let glowTint: UIColor
    let sideBand: CGFloat
    let cornerRadius: CGFloat
    let threeFingerDrags: Bool
    let onOps: ([PointerOp], CFTimeInterval) -> Void
    let onTouchingChanged: (Bool) -> Void

    func makeUIView(context: Context) -> TrackpadTouchView {
        let view = TrackpadTouchView()
        view.glowTint = glowTint
        view.sideBand = sideBand
        view.surfaceCornerRadius = cornerRadius
        view.threeFingerDrags = threeFingerDrags
        view.onOps = onOps
        view.onTouchingChanged = onTouchingChanged
        view.observesTouchesElsewhere = isEnabled
        return view
    }

    func updateUIView(_ view: TrackpadTouchView, context: Context) {
        if view.glowTint != glowTint { view.glowTint = glowTint }
        if view.sideBand != sideBand { view.sideBand = sideBand }
        if view.threeFingerDrags != threeFingerDrags { view.threeFingerDrags = threeFingerDrags }
        view.onOps = onOps
        view.onTouchingChanged = onTouchingChanged
        let wasEnabled = view.observesTouchesElsewhere
        view.observesTouchesElsewhere = isEnabled
        if wasEnabled, !isEnabled {
            // Deferred: cancelling reports back into SwiftUI state, which
            // can't change mid-update. The page may be back by then.
            DispatchQueue.main.async {
                if !view.observesTouchesElsewhere { view.cancelGesture() }
            }
        }
    }

    static func dismantleUIView(_ view: TrackpadTouchView, coordinator: ()) {
        view.cancelGesture()
    }
}

#Preview("Trackpad") {
    TrackpadControl(isCompact: false)
        .environmentObject(
            AppController(sshClient: SSHClient(), platformRegistry: PlatformRegistry())
        )
        .preferredColorScheme(.dark)
}
