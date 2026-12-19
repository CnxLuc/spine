import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Spine in the share sheet. It saves what you shared for the app to pick up
/// (from Safari, the whole page as you see it) and says so, then gets out of
/// the way.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let host = UIHostingController(rootView: ShareCard(model: model) { [weak self] in self?.finish() })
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
            title = (results["title"] as? String) ?? title
            page = results["html"] as? String
        }
        if url == nil {
            do {
                for provider in providers {
                    if let book = try await saveBook(from: provider) {
                        await savedBook(book)
                        return
                    }
                }
            } catch {
                model.state = .failed(error.localizedDescription)
                return
            }
        }
        // From other apps: a link, or text with a link in it.
        if url == nil, let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }),
           let item = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) {
            url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
        }
        if url == nil, let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }),
           let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
            url = Self.link(in: text)
            if title == nil { title = text }
        }

        if let url, url.isFileURL {
            do {
                let book = try await Task.detached { try Inbox.putBook(fileURL: url) }.value
                await savedBook(book)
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
            try Inbox.put(url: url, title: title, page: page)
            let host = url.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
            model.state = .saved(title: (title?.isEmpty == false ? title : nil) ?? host, site: host)
            try? await Task.sleep(for: .seconds(1.6))
            finish()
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

    private func savedBook(_ book: InboxBook) async {
        model.state = .saved(title: book.filename, site: "Book", queued: true)
        try? await Task.sleep(for: .seconds(1.6))
        finish()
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
}

@Observable
final class ShareModel {
    enum State {
        case saving
        case saved(title: String, site: String, queued: Bool = false)
        case failed(String)
    }

    var state: State = .saving
    var closing = false
}

private struct ShareCard: View {
    let model: ShareModel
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

    var body: some View {
        ZStack {
            paper.ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer()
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
                case .saved(let article, let site, let queued):
                    title(queued ? "Queued for Spine" : "Saved to Spine")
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
                Spacer()
                Text(confirmation)
                    .font(.subheadline)
                    .foregroundStyle(ink3)
                    .multilineTextAlignment(.center)
                    .opacity(stateKey == "saved" ? 1 : 0)
                    .padding(.bottom, 18)
                Button(action: onClose) {
                    Text("Done")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 52)
                        .foregroundStyle(paper)
                        .background(ink, in: Capsule())
                }
                .buttonStyle(.plain)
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

    private var confirmation: String {
        if case .saved(_, _, true) = model.state { return "Spine will import this book when you open the app." }
        return "It’s in your library, ready when you open Spine."
    }

    private var stateKey: String {
        switch model.state {
        case .saving: "saving"
        case .saved: "saved"
        case .failed: "failed"
        }
    }
}
