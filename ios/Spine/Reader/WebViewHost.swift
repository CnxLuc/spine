import SafariServices
import SwiftUI
import WebKit

/// Puts the reader's web view, which outlives any one screen, into SwiftUI.
struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    let palette: Palette
    var turnsPages = false

    func makeUIView(context: Context) -> PageContainer {
        let container = PageContainer()
        container.backgroundColor = .clear
        container.turnsPages = turnsPages
        attach(to: container)
        style()
        return container
    }

    func updateUIView(_ container: PageContainer, context: Context) {
        if webView.superview !== container {
            attach(to: container)
        }
        container.turnsPages = turnsPages
        style()
    }

    private func attach(to container: UIView) {
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.removeFromSuperview()
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    private func style() {
        let color = palette.uiBackground
        webView.backgroundColor = color
        webView.scrollView.backgroundColor = color
        webView.underPageBackgroundColor = color
        webView.scrollView.indicatorStyle = palette.isDark ? .white : .black
    }
}

/// Holds the page. While its pages turn, iOS 26's swipe back from anywhere on the
/// screen is off: a quick flick to the page before closed the article instead.
/// The back button and a swipe from the screen's edge still leave.
///
/// Beside the library's column there is nothing to go back to, and the column's
/// own swipe from the edge is off too: whenever the page was slow to answer a
/// touch, the column came in instead of the page before. Its button still opens it.
final class PageContainer: UIView {
    /// The swipes held off, to give back.
    private var held: [UIGestureRecognizer] = []

    var turnsPages = false {
        didSet { if turnsPages != oldValue { holdSwipes() } }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { holdSwipes() }
    }

    /// A fold or a resize can bring the column, and its swipe, anew.
    override func layoutSubviews() {
        super.layoutSubviews()
        if window != nil { holdSwipes() }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { giveBackSwipes() }
        super.willMove(toWindow: newWindow)
    }

    private func holdSwipes() {
        guard turnsPages else { return giveBackSwipes() }
        for swipe in swipes() where swipe.isEnabled {
            swipe.isEnabled = false
            held.append(swipe)
        }
    }

    private func giveBackSwipes() {
        for swipe in held { swipe.isEnabled = true }
        held = []
    }

    private func swipes() -> [UIGestureRecognizer] {
        var swipes: [UIGestureRecognizer] = []
        for responder in sequence(first: self as UIResponder, next: \.next) {
            if let navigation = responder as? UINavigationController {
                if let swipe = navigation.interactiveContentPopGestureRecognizer { swipes.append(swipe) }
            } else if let view = responder as? UIView, !(view.next is UINavigationController) {
                // On a navigation controller's own view, that is the way back.
                swipes += (view.gestureRecognizers ?? []).filter { $0 is UIScreenEdgePanGestureRecognizer }
            }
        }
        return swipes
    }
}

/// A web page in Safari's own sheet, for links out of the article. Since iOS 26
/// Safari colours its own controls to suit its glass, so tint is ignored.
struct SafariView: UIViewControllerRepresentable {
    let url: URL
    let tint: Color

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.barCollapsingEnabled = true
        let controller = SFSafariViewController(url: url, configuration: configuration)
        controller.dismissButtonStyle = .close
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
