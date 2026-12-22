import SwiftUI

/// How the control screen arranges itself, decided from the space it has
/// rather than the device, so a window or half of a folded display lays out
/// like the phone or iPad it resembles.
struct ControlScreenLayout: Equatable {
    /// The gap a partly folded display leaves, in the holder's own space. Each
    /// page puts its name and status on one side and its controls on the other.
    var fold: CGRect?
    /// Wide and short: the readout tightens above the controls and the key pad
    /// moves its utility keys beside the pad.
    var isLandscape: Bool
    /// Room for iPad-sized controls.
    var isLarge: Bool

    var scale: CGFloat { isLarge ? Self.largeScale : 1 }

    private static let largeScale: CGFloat = 1.4

    /// Below this, times `scale`, the stacked key pad's caps shrink, so a wide
    /// space is better served by the landscape arrangement.
    private static let stackedMinHeight: CGFloat = 600
    /// A five-action transport row at `scale` 1.4, with margins.
    private static let largeMinWidth: CGFloat = 520
    /// A fold nearer an edge than the key pad is wide leaves nothing to split.
    private static let minHalf: CGFloat = 280

    init(size: CGSize, fold: CGRect?, isRegular: Bool) {
        let bounds = CGRect(origin: .zero, size: size)
        var controls = bounds
        if let fold {
            let halves = Self.halves(of: bounds, around: fold)
            let isRow = fold.width > fold.height
            let sides = isRow
                ? [halves.readout.height, halves.controls.height]
                : [halves.readout.width, halves.controls.width]
            if sides.allSatisfy({ $0 >= Self.minHalf }) {
                self.fold = fold
                controls = halves.controls
            }
        }
        isLarge = isRegular && controls.width >= Self.largeMinWidth
        isLandscape = controls.width > controls.height
            && controls.height < Self.stackedMinHeight * (isLarge ? Self.largeScale : 1)
    }

    /// Where the controls' half starts when the fold runs top to bottom.
    var controlsLeading: CGFloat {
        guard let fold, fold.height > fold.width else { return 0 }
        return fold.maxX
    }

    /// The same layout for a page whose top edge sits at `y` in this one's
    /// space. Only the vertical offset: a page mid-swipe is off to one side,
    /// and must lay out as it will once it lands.
    func inPage(at y: CGFloat) -> ControlScreenLayout {
        var page = self
        page.fold = fold?.offsetBy(dx: 0, dy: -y)
        return page
    }

    /// The two sides of a fold: name and status above or leading, controls
    /// below or trailing.
    static func halves(of bounds: CGRect, around fold: CGRect) -> (readout: CGRect, controls: CGRect) {
        let isRow = fold.width > fold.height
        let edge: CGRectEdge = isRow ? .minYEdge : .minXEdge
        let before = isRow ? fold.minY - bounds.minY : fold.minX - bounds.minX
        let (readout, rest) = bounds.divided(atDistance: max(0, before), from: edge)
        let controls = rest.divided(atDistance: isRow ? fold.height : fold.width, from: edge).remainder
        return (readout, controls)
    }
}

extension GeometryProxy {
    /// The fold's frame in this view's space while the device is partly
    /// folded. Nil when flat, closed, or on a device without one.
    var fold: CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        let bounds = CGRect(origin: .zero, size: size)
        return reservedRegions(kind: .division)
            .first { $0.isActive && $0.frame.intersects(bounds) }?
            .frame
    }
}

/// A page's name-and-status block and its controls: stacked and centred as
/// one group, or one on each side of a fold.
struct PlatformPageLayout: Layout {
    var spacing: CGFloat
    /// How far above the page's centre the group sits while it has the room.
    var lift: CGFloat
    var fold: CGRect?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let readout = subviews[0], controls = subviews[1]

        if let fold {
            let halves = ControlScreenLayout.halves(
                of: bounds,
                around: fold.offsetBy(dx: bounds.minX, dy: bounds.minY)
            )
            for (subview, half) in [(readout, halves.readout), (controls, halves.controls)] {
                subview.place(
                    at: CGPoint(x: half.midX, y: half.midY),
                    anchor: .center,
                    proposal: ProposedViewSize(half.size)
                )
            }
            return
        }

        let readoutHeight = readout.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
        // The controls get what the readout leaves, so a key pad shrinks its
        // caps rather than pushing the readout off the top.
        let controlsHeight = controls.sizeThatFits(ProposedViewSize(
            width: bounds.width,
            height: max(0, bounds.height - readoutHeight - spacing)
        )).height
        let height = readoutHeight + spacing + controlsHeight
        let top = max(bounds.minY, bounds.midY - lift - height / 2)
        readout.place(
            at: CGPoint(x: bounds.midX, y: top),
            anchor: .top,
            proposal: ProposedViewSize(width: bounds.width, height: readoutHeight)
        )
        controls.place(
            at: CGPoint(x: bounds.midX, y: top + readoutHeight + spacing),
            anchor: .top,
            proposal: ProposedViewSize(width: bounds.width, height: controlsHeight)
        )
    }
}

/// The system page control on its own. A pager's built-in one can't leave
/// the pager's centre, which is where a top-to-bottom fold runs.
struct PageControl: UIViewRepresentable {
    let count: Int
    @Binding var selected: Int

    func makeCoordinator() -> Coordinator { Coordinator(selected: $selected) }

    func makeUIView(context: Context) -> UIPageControl {
        let control = UIPageControl()
        control.hidesForSinglePage = true
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .valueChanged)
        return control
    }

    func updateUIView(_ control: UIPageControl, context: Context) {
        context.coordinator.selected = $selected
        control.numberOfPages = count
        control.currentPage = selected
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIPageControl, context: Context) -> CGSize? {
        uiView.size(forNumberOfPages: count)
    }

    final class Coordinator: NSObject {
        var selected: Binding<Int>

        init(selected: Binding<Int>) { self.selected = selected }

        @objc func changed(_ control: UIPageControl) {
            selected.wrappedValue = control.currentPage
        }
    }
}
