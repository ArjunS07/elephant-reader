import SwiftUI
import UIKit

/// Navigation bars in the palette's background with Bitter titles. SwiftUI's
/// `toolbarBackground` replaces a bar's appearance and drops its title fonts,
/// so the bars are styled here instead, again whenever the theme changes.
@MainActor
enum Chrome {
    static func apply(_ palette: Palette) {
        let ink = UIColor(palette.fg)
        let large: [NSAttributedString.Key: Any] = [.font: Typography.uiDisplay(32, style: .largeTitle), .foregroundColor: ink]
        let inline: [NSAttributedString.Key: Any] = [.font: Typography.uiDisplay(17, style: .headline), .foregroundColor: ink]

        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = UIColor(palette.bg)
        nav.shadowColor = UIColor(palette.border)
        nav.largeTitleTextAttributes = large
        nav.titleTextAttributes = inline
        let edge = UINavigationBarAppearance()
        edge.configureWithTransparentBackground()
        edge.largeTitleTextAttributes = large
        edge.titleTextAttributes = inline

        let proxy = UINavigationBar.appearance()
        proxy.standardAppearance = nav
        proxy.compactAppearance = nav
        proxy.scrollEdgeAppearance = edge

        // The proxy only reaches bars created from now on; restyle the rest.
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene else { continue }
            for window in scene.windows {
                for bar in navigationBars(in: window) {
                    bar.standardAppearance = nav
                    bar.compactAppearance = nav
                    bar.scrollEdgeAppearance = edge
                }
            }
        }
    }

    private static func navigationBars(in view: UIView) -> [UINavigationBar] {
        if let bar = view as? UINavigationBar { return [bar] }
        return view.subviews.flatMap(navigationBars(in:))
    }
}

/// Hides the tab bar while the view it's attached to is on screen. SwiftUI's
/// `.toolbar(.hidden, for: .tabBar)` leaves the bar's items drawn over the
/// page on iOS 17, so this sets the UIKit bar directly.
struct TabBarHidden: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            setHidden(true, animated: animated)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            setHidden(false, animated: animated)
        }

        private func setHidden(_ hidden: Bool, animated: Bool) {
            guard let bar = tabBarController?.tabBar else { return }
            // Follow the push or pop instead of popping in or out ahead of it.
            if animated, let coordinator = transitionCoordinator {
                if hidden { bar.isHidden = true } else {
                    coordinator.animate(alongsideTransition: nil) { context in
                        if !context.isCancelled { bar.isHidden = false } else { bar.isHidden = true }
                    }
                }
            } else {
                bar.isHidden = hidden
            }
        }
    }
}
