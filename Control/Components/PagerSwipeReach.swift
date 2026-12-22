import SwiftUI
import UIKit

/// Leaves going back to the leading edge of the screen, and gives sideways
/// swipes everywhere else on it to the pager.
///
/// Since iOS 26 a navigation stack also goes back on a swipe from anywhere
/// its content doesn't scroll sideways. On the control screen that was the
/// title bar, the page dots, and everything from the volume row down: right
/// where a thumb swipes between pages.
struct PagerSwipeReach: UIViewControllerRepresentable {
    /// Changes when the pager is rebuilt.
    let pagerIdentity: AnyHashable

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        // After the update that rebuilds the pager.
        DispatchQueue.main.async { controller.reach() }
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.handBack()
    }

    final class Controller: UIViewController {
        private var isShowing = false
        private weak var navigation: UINavigationController?
        private weak var pager: UIScrollView?
        private var borrowed: UIPanGestureRecognizer?

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isShowing = true
            reach()
        }

        // The stack and its gestures are shared with the screens before
        // and after this one.
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isShowing = false
            handBack()
        }

        func reach() {
            // Earlier systems only go back from the edge, and on them the
            // volume slider loses its drags to a pager listening this widely.
            guard #available(iOS 26.0, *) else { return }
            guard isShowing, let navigation = navigationController else { return }
            self.navigation = navigation
            navigation.interactiveContentPopGestureRecognizer?.isEnabled = false
            let found = navigation.topViewController.flatMap { Self.pager(in: $0.view) }
            if found === pager, borrowed?.view === navigation.view { return }
            returnPan()
            guard let found else { return }
            // The pager's own recognizer, listening from the whole screen.
            // Views that keep a drag for themselves (the trackpad, the
            // volume slider) still do.
            pager = found
            borrowed = found.panGestureRecognizer
            navigation.view.addGestureRecognizer(found.panGestureRecognizer)
        }

        func handBack() {
            if #available(iOS 26.0, *) {
                navigation?.interactiveContentPopGestureRecognizer?.isEnabled = true
            }
            returnPan()
        }

        private func returnPan() {
            guard let borrowed else { return }
            if let pager {
                pager.addGestureRecognizer(borrowed)
            } else {
                borrowed.view?.removeGestureRecognizer(borrowed)
            }
            self.borrowed = nil
            pager = nil
        }

        /// The outermost one: a page may hold a pager of its own.
        private static func pager(in view: UIView) -> UIScrollView? {
            if let scrollView = view as? UIScrollView, scrollView.isPagingEnabled { return scrollView }
            for subview in view.subviews {
                if let found = pager(in: subview) { return found }
            }
            return nil
        }
    }
}
