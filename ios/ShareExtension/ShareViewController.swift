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

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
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
        case saved(title: String, site: String)
        case failed(String)
    }

    var state: State = .saving
}

private struct ShareCard: View {
    let model: ShareModel
    let onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    // The reader's paper, or Dusk, as the app would show.
    private var dark: Bool {
        switch AppGroup.defaults.string(forKey: "theme") ?? "auto" {
        case "dusk", "night": true
        case "paper", "white", "sepia": false
        default: scheme == .dark
        }
    }
    private var paper: Color { dark ? Color(red: 0.188, green: 0.184, blue: 0.173) : Color(red: 0.992, green: 0.988, blue: 0.976) }
    private var ink: Color { dark ? Color(red: 0.937, green: 0.929, blue: 0.898) : Color(red: 0.122, green: 0.118, blue: 0.114) }
    private var ink2: Color { dark ? Color(red: 0.69, green: 0.682, blue: 0.647) : Color(red: 0.369, green: 0.365, blue: 0.349) }
    private var accent: Color { dark ? Color(red: 0.678, green: 0.839, blue: 0.91) : Color(red: 0.18, green: 0.388, blue: 0.478) }

    var body: some View {
        VStack {
            Spacer()
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    Circle().fill(accent.opacity(0.14)).frame(width: 46, height: 46)
                    switch model.state {
                    case .saving:
                        ProgressView().tint(accent)
                    case .saved:
                        Image(systemName: "checkmark")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(accent)
                            .transition(.scale.combined(with: .opacity))
                    case .failed:
                        Image(systemName: "exclamationmark")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(accent)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    switch model.state {
                    case .saving:
                        Text("Saving to Spine…").font(.system(size: 16, weight: .semibold)).foregroundStyle(ink)
                    case .saved(let title, let site):
                        Text("Saved to Spine").font(.system(size: 16, weight: .semibold)).foregroundStyle(ink)
                        Text(title).font(.system(size: 14)).foregroundStyle(ink2).lineLimit(2)
                        if title != site { Text(site).font(.system(size: 12.5)).foregroundStyle(ink2.opacity(0.8)) }
                    case .failed(let message):
                        Text("Not saved").font(.system(size: 16, weight: .semibold)).foregroundStyle(ink)
                        Text(message).font(.system(size: 14)).foregroundStyle(ink2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .background(paper, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 30, y: 12)
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .animation(.spring(duration: 0.45, bounce: 0.3), value: stateKey)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onClose)
    }

    private var stateKey: String {
        switch model.state {
        case .saving: "saving"
        case .saved: "saved"
        case .failed: "failed"
        }
    }
}
