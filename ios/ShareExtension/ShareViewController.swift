import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Spine in the share sheet. It saves what you shared for the app to pick up
/// (from Safari, the whole page as you see it), then offers Read now to jump
/// straight into Spine or a tap anywhere to return to what you were reading.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let host = UIHostingController(rootView: ShareCard(
            model: model,
            onReadNow: { [weak self] destination in self?.openInApp(destination) },
            onClose: { [weak self] in self?.finish() }
        ))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        Task { await receive() }
    }


    private func receive() async {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        var url: URL?
        var title = items.first?.attributedContentText?.string
        var page: String?

        // From Safari: the page itself, run through Preprocess.js.
        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) }),
           let item = try? await provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier),
           let dictionary = item as? NSDictionary,
           let results = dictionary[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any] {
            url = (results["url"] as? String).flatMap(URL.init(string:))
            // Empty from a PDF, which has no page and often no title.
            func text(_ key: String) -> String? {
                (results[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
            }
            title = text("title") ?? title
            page = text("html")
        }
        if url == nil {
            do {
                for provider in providers {
                    if let book = try await saveBook(from: provider) {
                        savedBook(book)
                        return
                    }
                }
            } catch {
                model.state = .failed(error.localizedDescription)
                return
            }
        }
        // From other apps: a link, or text with a link in it. Some apps (such as
        // the FT app) attach both a URL and plain text carrying the headline.
        if url == nil, let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }),
           let item = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) {
            url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
        }
        if (url == nil || title == nil),
           let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }),
           let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
            if url == nil { url = Self.link(in: text) }
            if title == nil { title = Self.headline(from: text, removing: url) }
        }

        if let url, url.isFileURL {
            do {
                let book = try await Task.detached { try Inbox.putBook(fileURL: url) }.value
                savedBook(book)
            } catch {
                model.state = .failed(error.localizedDescription)
            }
            return
        }
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            model.state = .failed("There’s no web link here for Spine to save.")
            return
        }
        do {
            let item = try Inbox.put(url: url, title: title, page: page)
            let host = url.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            model.state = .saved(
                title: (title?.isEmpty == false ? title : nil) ?? host,
                site: host,
                destination: .article(inboxID: item.id, url: url)
            )
        } catch {
            model.state = .failed("Spine couldn’t save this. Try again.")
        }
    }

    private func saveBook(from provider: NSItemProvider) async throws -> InboxBook? {
        let name = provider.suggestedName
        let types = [(UTType.epub.identifier, "epub"), (UTType.pdf.identifier, "pdf"), ("net.daringfireball.markdown", "md")]
        if let (type, ext) = types.first(where: { provider.hasItemConformingToTypeIdentifier($0.0) }) {
            // loadFileRepresentation deletes its copy when the callback returns.
            do {
                return try await withCheckedThrowingContinuation { continuation in
                    provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                        guard let url else {
                            continuation.resume(throwing: error ?? BookFileError.unreadable)
                            return
                        }
                        continuation.resume(with: Result {
                            try Inbox.copyBook(fileURL: url, title: name, providerExtension: ext)
                        })
                    }
                }
            } catch {
                guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { throw error }
            }
        }
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }
        let item = try await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier)
        guard let file = (item as? URL) ?? (item as? Data).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }),
              file.isFileURL else { return nil }
        return try await Task.detached { try Inbox.putBook(fileURL: file, title: name) }.value
    }

    private func savedBook(_ book: InboxBook) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        model.state = .saved(title: book.filename, site: "Book", destination: .book(inboxID: book.id))
    }

    private func openInApp(_ destination: SpineDeepLink) {
        guard !model.opening, !model.closing else { return }
        model.opening = true
        model.openFailed = false
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let url = destination.url

        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:]) { [weak self] success in
                    self?.didAttemptOpen(success: success)
                }
                return
            }
            responder = current.next
        }
        guard let context = extensionContext else {
            didAttemptOpen(success: false)
            return
        }
        context.open(url) { [weak self] success in
            Task { @MainActor [weak self] in
                self?.didAttemptOpen(success: success)
            }
        }
    }

    private func didAttemptOpen(success: Bool) {
        if success {
            model.closing = true
            extensionContext?.completeRequest(returningItems: nil)
            return
        }
        model.opening = false
        model.openFailed = true
    }

    private func finish() {
        guard !model.closing else { return }
        withAnimation(.easeIn(duration: 0.22)) { model.closing = true }
        Task {
            try? await Task.sleep(for: .milliseconds(240))
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    private static func link(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url).first
    }

    /// Strips the shared link out of plain-text share payloads (like "Headline https://on.ft.com/...")
    /// so the share card shows the article's title instead of a raw URL.
    private static func headline(from text: String, removing url: URL?) -> String? {
        var cleaned = text
        if let raw = url?.absoluteString {
            cleaned = cleaned.replacingOccurrences(of: raw, with: "")
        }
        cleaned = cleaned
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:|")))
        return cleaned.isEmpty ? nil : cleaned
    }
}

@Observable
final class ShareModel {
    enum State {
        case saving
        case saved(title: String, site: String, destination: SpineDeepLink)
        case failed(String)

        var isQueuedBook: Bool {
            if case .saved(_, _, .book) = self { return true }
            return false
        }
    }

    var state: State = .saving
    var opening = false
    var openFailed = false
    var closing = false
}

private struct ShareCard: View {
    let model: ShareModel
    let onReadNow: (SpineDeepLink) -> Void
    let onClose: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var shown = false

    // The reader's paper, or Dusk, as the app would show it.
    private var dark: Bool {
        switch AppGroup.defaults.string(forKey: "theme") ?? "auto" {
        case "dusk", "night": true
        case "paper", "white", "sepia": false
        default: scheme == .dark
        }
    }
    private var paper: Color { dark ? Color(red: 0.122, green: 0.118, blue: 0.114) : Color(red: 0.941, green: 0.933, blue: 0.902) }
    private var ink: Color { dark ? Color(red: 0.937, green: 0.929, blue: 0.898) : Color(red: 0.122, green: 0.118, blue: 0.114) }
    private var ink2: Color { dark ? Color(red: 0.69, green: 0.682, blue: 0.647) : Color(red: 0.369, green: 0.365, blue: 0.349) }
    private var ink3: Color { dark ? Color(red: 0.502, green: 0.494, blue: 0.467) : Color(red: 0.545, green: 0.537, blue: 0.51) }
    private var accent: Color { dark ? Color(red: 0.678, green: 0.839, blue: 0.91) : Color(red: 0.18, green: 0.388, blue: 0.478) }

    private var canDismissByTap: Bool {
        switch model.state {
        case .saving: false
        case .saved, .failed: !model.opening
        }
    }

    var body: some View {
        ZStack {
            paper
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    if canDismissByTap { onClose() }
                }

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(dark ? ink : ink2)
                            .frame(width: 34, height: 34)
                            .background(ink.opacity(dark ? 0.14 : 0.08), in: Circle())
                            .overlay(Circle().strokeBorder(ink.opacity(dark ? 0.18 : 0.10), lineWidth: 0.75))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
                .padding(.top, 8)
                .padding(.trailing, -10)

                VStack(spacing: 0) {
                    Spacer(minLength: 16)
                    ZStack {
                        Circle().fill(accent.opacity(0.13)).frame(width: 78, height: 78)
                        switch model.state {
                        case .saving:
                            ProgressView().tint(accent).controlSize(.large)
                        case .saved:
                            Image(systemName: "checkmark")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(accent)
                                .transition(.scale(scale: 0.4).combined(with: .opacity))
                        case .failed:
                            Image(systemName: "exclamationmark")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(accent)
                        }
                    }
                    .scaleEffect(shown ? 1 : 0.8)
                    .padding(.bottom, 26)
                    switch model.state {
                    case .saving:
                        title("Saving to Spine…")
                    case .saved(let article, let site, _):
                        title(model.state.isQueuedBook ? "Queued for Spine" : "Saved to Spine")
                        Text(article)
                            .font(.custom("Newsreader16pt-Regular", size: 20, relativeTo: .title3))
                            .foregroundStyle(ink2)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.top, 10)
                        if article != site {
                            Text(site).font(.subheadline).foregroundStyle(ink3).padding(.top, 6)
                        }
                    case .failed(let message):
                        title("Not saved")
                        Text(message).font(.subheadline).foregroundStyle(ink2).multilineTextAlignment(.center).padding(.top, 10)
                    }
                    Spacer(minLength: 16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    if canDismissByTap { onClose() }
                }

                VStack(spacing: 14) {
                    switch model.state {
                    case .saving:
                        Color.clear.frame(height: 52)
                        Text("Tap anywhere to dismiss")
                            .font(.subheadline)
                            .opacity(0)
                            .accessibilityHidden(true)
                    case .saved(_, _, let destination):
                        Button { onReadNow(destination) } label: {
                            Text("Read now")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 52)
                                .foregroundStyle(paper)
                                .background(ink, in: Capsule())
                        }
                        .buttonStyle(ShareButtonPress())
                        .disabled(model.opening)
                        .opacity(model.opening ? 0.72 : 1)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))

                        Text(model.openFailed ? "Open Spine to read it." : "Tap anywhere to dismiss")
                            .font(.subheadline)
                            .foregroundStyle(model.openFailed ? ink2 : ink3)
                            .multilineTextAlignment(.center)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if canDismissByTap { onClose() }
                            }
                    case .failed:
                        Button(action: onClose) {
                            Text("Done")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 52)
                                .foregroundStyle(paper)
                                .background(ink, in: Capsule())
                        }
                        .buttonStyle(ShareButtonPress())
                        Text("Tap anywhere to dismiss")
                            .font(.subheadline)
                            .foregroundStyle(ink3)
                            .multilineTextAlignment(.center)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if canDismissByTap { onClose() }
                            }
                    }
                }
            }
            .padding(.horizontal, 30)
            .padding(.bottom, 20)
            .frame(maxWidth: 420)
            .opacity(model.closing ? 0 : 1)
            .animation(.spring(duration: 0.45, bounce: 0.35), value: stateKey)
        }
        .onAppear {
            withAnimation(.spring(duration: 0.5, bounce: 0.4)) { shown = true }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.custom("NewsreaderRoman-SemiBold", size: 30, relativeTo: .title))
            .foregroundStyle(ink)
            .multilineTextAlignment(.center)
    }

    private var stateKey: String {
        switch model.state {
        case .saving: "saving"
        case .saved: "saved"
        case .failed: "failed"
        }
    }
}

private struct ShareButtonPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.25), value: configuration.isPressed)
    }
}
