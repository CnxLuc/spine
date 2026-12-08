import SwiftUI
import UniformTypeIdentifiers

/// Adding an article by its link: paste it, or type it.
struct AddLinkSheet: View {
    let onAdd: (URL) -> Void

    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var clipboard = Clipboard()
    @State private var notALink = false
    @FocusState private var focused: Bool

    private var url: URL? { Links.first(in: text) }
    private static let notALinkHint = "This isn’t a link. Paste a web address, like example.com/essay."

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Paste the link to an essay, a post or a story. Spine finds the article and keeps it here.")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Image(systemName: "link")
                        .foregroundStyle(palette.ink3)
                    TextField("https://", text: $text)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($focused)
                        .onSubmit(submit)
                        .foregroundStyle(palette.ink)
                    if !text.isEmpty {
                        Button { text = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(palette.ink4)
                        }
                        .accessibilityLabel("Clear")
                    }
                }
                .font(.system(size: 17))
                .padding(.horizontal, 14)
                .frame(height: 52)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.line, lineWidth: 1))
                .onChange(of: text) { notALink = false }

                // Once Add or Go found no link in what was typed.
                if notALink {
                    Text(Self.notALinkHint)
                        .font(.footnote)
                        .foregroundStyle(palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 12) {
                    if clipboard.hasLink {
                        PasteButton(payloadType: URL.self) { urls in
                            guard let first = urls.first else { return }
                            text = first.absoluteString
                            submit()
                        }
                        .buttonBorderShape(.capsule)
                        .labelStyle(.titleAndIcon)
                        .tint(palette.ink)
                    }
                    Spacer()
                    Button(action: submit) {
                        Text("Add")
                            .font(.system(size: 16, weight: .semibold))
                            .padding(.horizontal, 22)
                            .frame(height: 44)
                            .foregroundStyle(palette.bg)
                            .background(url == nil ? palette.ink4 : palette.ink, in: Capsule())
                    }
                    .buttonStyle(PressStyle())
                    // Grey until there's a link, but a tap says why.
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .background(palette.bg.ignoresSafeArea())
            .navigationTitle("Add a link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
        .presentationDetents([.height(300), .medium])
        .presentationDragIndicator(.visible)
        .onAppear { focused = true }
    }

    private func submit() {
        guard let url else {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            notALink = true
            focused = true
            Haptics.tap("warning")
            AccessibilityNotification.Announcement(Self.notALinkHint).post()
            return
        }
        Haptics.tap("light")
        onAdd(url)
    }
}

/// Finding a web address in whatever was shared or pasted.
nonisolated enum Links {
    static func first(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host() != nil {
            return url
        }
        if !trimmed.contains(" "), trimmed.contains("."), let url = URL(string: "https://\(trimmed)"), url.host()?.contains(".") == true {
            return url
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        return detector.matches(in: trimmed, range: range)
            .compactMap(\.url)
            .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }
}
