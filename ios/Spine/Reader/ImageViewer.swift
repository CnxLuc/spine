import SwiftUI
import UIKit

/// A picture from the article, full screen on the page's paper. Pinch or
/// double-tap to zoom; swipe it away to go back.
struct ImageViewer: View {
    let item: ImageItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var image: UIImage?
    @State private var pull: CGFloat = 0
    @State private var failed = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                palette.bg
                    .opacity(1 - min(0.7, pull / 360))
                    .ignoresSafeArea()
                if let image {
                    ZoomableImage(image: image, safeArea: proxy.safeAreaInsets, pull: $pull) { dismiss() }
                        .ignoresSafeArea()
                        .accessibilityLabel(item.alt.isEmpty ? (item.caption.isEmpty ? "Picture" : item.caption) : item.alt)
                } else if failed {
                    Label("This picture didn’t load", systemImage: "photo")
                        .font(.subheadline)
                        .foregroundStyle(palette.ink2)
                } else {
                    ProgressView().tint(palette.ink2)
                }
                VStack {
                    HStack {
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.callout.weight(.semibold))
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .accessibilityLabel("Close")
                        // A bar button, like iOS's own: it grows only so far,
                        // and a long press shows it large.
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .accessibilityShowsLargeContentViewer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    Spacer()
                    if !item.caption.isEmpty {
                        Text(item.caption)
                            .font(.subheadline)
                            .foregroundStyle(palette.ink2)
                            .multilineTextAlignment(.center)
                            .lineLimit(usually: 5)
                            .padding(.horizontal, 28)
                            .padding(.bottom, 12)
                    }
                }
                .opacity(1 - min(1, pull / 120))
            }
        }
        .preferredColorScheme(palette.colorScheme)
        .task { await load() }
        .statusBarHidden()
    }

    private func load() async {
        for url in [item.src, item.preview].compactMap({ $0 }) {
            if let (data, _) = try? await URLSession.shared.data(from: url), let loaded = UIImage(data: data) {
                withAnimation(.easeOut(duration: 0.25)) { image = loaded }
                return
            }
        }
        failed = true
    }
}

/// Tells its owner each time it lays out, so the picture can be fitted once
/// the screen has a size.
private final class LayoutScrollView: UIScrollView {
    var onLayout: ((UIScrollView) -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(self)
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let safeArea: EdgeInsets
    @Binding var pull: CGFloat
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = LayoutScrollView()
        scrollView.onLayout = { [weak coordinator = context.coordinator] view in coordinator?.layout(view) }
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.backgroundColor = .clear
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.layer.cornerRadius = 6
        imageView.clipsToBounds = true
        scrollView.addSubview(imageView)
        context.coordinator.imageView = imageView
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.layout(scrollView)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomableImage
        weak var imageView: UIImageView?
        private var laidOut = CGSize.zero
        private var laidOutSafeArea = EdgeInsets()

        init(_ parent: ZoomableImage) {
            self.parent = parent
        }

        func layout(_ scrollView: UIScrollView) {
            guard let imageView, scrollView.bounds.size != .zero,
                  scrollView.bounds.size != laidOut || parent.safeArea != laidOutSafeArea else { return }
            laidOut = scrollView.bounds.size
            laidOutSafeArea = parent.safeArea
            if scrollView.zoomScale != 1 { scrollView.zoomScale = 1 }
            let safe = parent.safeArea
            let padding = UIEdgeInsets(
                top: max(60, safe.top + 52),
                left: max(12, safe.leading + 12),
                bottom: max(60, safe.bottom + 44),
                right: max(12, safe.trailing + 12)
            )
            let bounds = scrollView.bounds.inset(by: padding)
            guard bounds.width > 0, bounds.height > 0 else { return }
            let size = imageView.image?.size ?? .zero
            guard size.width > 0, size.height > 0 else { return }
            let scale = min(bounds.width / size.width, bounds.height / size.height, 3)
            let fitted = CGSize(width: size.width * scale, height: size.height * scale)
            imageView.frame = CGRect(origin: .zero, size: fitted)
            scrollView.contentSize = fitted
            center(scrollView)
        }

        private func center(_ scrollView: UIScrollView) {
            guard let imageView else { return }
            let safe = parent.safeArea
            let usableWidth = scrollView.bounds.width - safe.leading - safe.trailing
            let usableHeight = scrollView.bounds.height - safe.top - safe.bottom
            let left = safe.leading + max(0, (usableWidth - imageView.frame.width) / 2)
            let right = safe.trailing + max(0, (usableWidth - imageView.frame.width) / 2)
            let top = safe.top + max(0, (usableHeight - imageView.frame.height) / 2)
            let bottom = safe.bottom + max(0, (usableHeight - imageView.frame.height) / 2)
            scrollView.contentInset = UIEdgeInsets(top: top, left: left, bottom: bottom, right: right)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            center(scrollView)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard scrollView.zoomScale <= 1.01 else {
                parent.pull = 0
                return
            }
            parent.pull = abs(scrollView.contentOffset.y + scrollView.contentInset.top)
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard scrollView.zoomScale <= 1.01 else { return }
            let pulled = abs(scrollView.contentOffset.y + scrollView.contentInset.top)
            if pulled > 90 || abs(velocity.y) > 1.6 { parent.onDismiss() }
        }

        @objc func doubleTapped(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView = recognizer.view as? UIScrollView, let imageView else { return }
            if scrollView.zoomScale > 1.01 {
                scrollView.setZoomScale(1, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let size = CGSize(width: scrollView.bounds.width / 2.5, height: scrollView.bounds.height / 2.5)
                scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}
