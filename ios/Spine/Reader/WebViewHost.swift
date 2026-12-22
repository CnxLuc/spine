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
final class PageContainer: UIView {
    var turnsPages = false {
        didSet { if turnsPages != oldValue { setSwipeBack(!turnsPages) } }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { setSwipeBack(!turnsPages) }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { setSwipeBack(true) }
        super.willMove(toWindow: newWindow)
    }

    private func setSwipeBack(_ enabled: Bool) {
        for responder in sequence(first: self as UIResponder, next: \.next) {
            (responder as? UINavigationController)?.interactiveContentPopGestureRecognizer?.isEnabled = enabled
        }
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
