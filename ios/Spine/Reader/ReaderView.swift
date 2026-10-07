import SwiftUI

enum ReaderSheet: String, Identifiable {
    case appearance, notes, contents
    var id: String { rawValue }
}

/// One article, read. The page is the extension's reader in a web view; the
/// chrome around it is the phone's own: glass buttons at the top, the lenses
/// at the bottom, both stepping aside while you read down.
struct ReaderView: View {
    let id: String

    @Environment(Library.self) private var library
    @Environment(ReaderSettings.self) private var settings
    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.openArticle) private var openArticle

    @State private var controller = ReaderPool.take()
    @State private var sheet: ReaderSheet?
    @State private var shown = false
    @State private var signInError: String?
    @State private var insets = EdgeInsets()
    @AppStorage("onboardLater", store: AppGroup.defaults) private var onboardLater = false

    private var record: ArticleRecord? { library.record(id) }
    private var palette: Palette { settings.palette(scheme) }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                palette.bg.ignoresSafeArea()
                WebViewHost(webView: controller.webView, palette: palette)
                    .ignoresSafeArea()
                // Paper over the page until it's laid out, so it never flashes.
                if record?.state != .ready || !shown {
                    palette.bg
                        .ignoresSafeArea()
                        .overlay { placeholder }
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .top) { topShade(proxy) }
            .overlay(alignment: .bottom) { bottom(proxy) }
            .onChange(of: proxy.size) {
                insets = Self.chromeInsets()
                controller.setInsets(insets)
            }
        }
        .environment(\.palette, palette)
        .toolbar { toolbar }
        .toolbarRole(.editor)
        .toolbar(controller.chromeHidden ? .hidden : .visible, for: .navigationBar)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .statusBarHidden(controller.chromeHidden)
        .preferredColorScheme(palette.colorScheme)
        .sheet(item: $sheet) { sheet in
            sheetContent(sheet)
                .environment(\.palette, palette)
                .preferredColorScheme(palette.colorScheme)
        }
        .sheet(item: $controller.footnote) { note in
            FootnoteSheet(note: note) {
                controller.footnote = nil
                var args: [String: Any] = ["anchor": note.anchor]
                if let number = note.number { args["number"] = number }
                controller.send("anchor", args)
            }
            .environment(\.palette, palette)
            .presentationDetents([.fraction(0.32), .medium, .large])
            .presentationBackground(palette.raised)
            .preferredColorScheme(palette.colorScheme)
        }
        .sheet(item: $controller.regroup) { choice in
            RegroupSheet(choice: choice) { index in
                controller.regroup = nil
                controller.send("regroupPick", ["list": choice.list, "index": index])
            }
            .environment(\.palette, palette)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .preferredColorScheme(palette.colorScheme)
        }
        .fullScreenCover(item: $controller.image) { item in
            ImageViewer(item: item).environment(\.palette, palette)
        }
        .fullScreenCover(item: $controller.link) { url in
            SafariView(url: url, tint: palette.accent).ignoresSafeArea()
        }
        .alert("Couldn’t sign in", isPresented: Binding(get: { signInError != nil }, set: { if !$0 { signInError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(signInError ?? "")
        }
        .task(id: record?.state) { await open() }
        .onChange(of: settings.appearanceKey(scheme)) {
            controller.send("appearance", settings.appearance(scheme))
        }
        .onChange(of: settings.ideasKey) {
            controller.send("ideas", settings.ideas)
        }
        .onChange(of: account.signedIn) {
            controller.send("access", access)
        }
        .onChange(of: phase) {
            if phase != .active { controller.send("save") }
        }
        .onDisappear {
            // A picture or a link opened over the page isn't leaving it.
            guard controller.image == nil, controller.link == nil else { return }
            let controller = controller
            Task { await controller.close() }
        }
    }

    // MARK: Opening

    private var access: [String: Any] {
        ["ready": account.signedIn, "consent": account.signedIn && AppGroup.defaults.bool(forKey: "consent")]
    }

    private func open() async {
        guard let record, record.state == .ready, !controller.isOpen,
              let content = library.content(record.id) else { return }
        insets = Self.chromeInsets()
        library.opened(record.id)
        let words = await controller.open(
            record,
            content: content,
            notes: library.notes(record.id),
            position: library.position(record.id),
            settings: settings.web(scheme),
            access: access,
            insets: insets
        )
        // The reader counts the piece itself, without its notes and references.
        if let words, words != record.words { library.update(record.id) { $0.words = words } }
        withAnimation(.easeOut(duration: 0.3)) { shown = true }
        #if DEBUG
        if let ratio = UserDefaults.standard.object(forKey: "SpineScroll") as? String, let value = Double(ratio) {
            try? await Task.sleep(for: .milliseconds(600))
            await controller.command("scrollRatio", ["ratio": value])
        }
        if let name = UserDefaults.standard.string(forKey: "SpineSheet"), let opened = ReaderSheet(rawValue: name) {
            try? await Task.sleep(for: .milliseconds(900))
            sheet = opened
        }
        #endif
    }

    /// Room for the chrome at the top and the lenses at the bottom. Taken from
    /// the window, not this view, so it stays put while the bars come and go.
    private static func chromeInsets() -> EdgeInsets {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        let safe = window?.safeAreaInsets ?? UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        let landscape = (window?.bounds.width ?? 0) > (window?.bounds.height ?? 1)
        let bar: CGFloat = landscape ? 32 : 44
        return EdgeInsets(top: max(safe.top, 20) + bar + 4, leading: 0, bottom: safe.bottom + 74, trailing: 0)
    }

    // MARK: Chrome

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Button { sheet = .contents } label: {
                VStack(spacing: 1) {
                    Text(record?.title ?? "")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .truncationMode(.tail)
                    Text(controller.meter.finished ? "Finished" : "\(controller.meter.left) min left")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.ink3)
                        .contentTransition(.numericText())
                }
                .frame(maxWidth: .infinity)
                .opacity(controller.pastTitle ? 1 : 0)
                .offset(y: controller.pastTitle ? 0 : 6)
            }
            .buttonStyle(.plain)
            .disabled(!controller.pastTitle)
            .accessibilityLabel("Contents")
            .accessibilityHint("Shows every section and how far through it you are")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { sheet = .appearance } label: {
                Text("Aa").font(.serif(19, weight: .medium))
            }
            .accessibilityLabel("Appearance")
            Button { sheet = .notes } label: {
                Image(systemName: "sparkles")
                    .symbolEffect(.pulse, options: .repeating, isActive: controller.ai.working)
            }
            .accessibilityLabel("Reading notes")
            moreMenu
        }
    }

    private var moreMenu: some View {
        Menu {
            Button { sheet = .contents } label: { Label("Contents", systemImage: "list.bullet") }
            if let url = record?.url {
                ShareLink(item: url, subject: Text(record?.title ?? ""), message: Text(record?.title ?? "")) {
                    Label("Share link", systemImage: "square.and.arrow.up")
                }
            }
            Section("Copy") {
                Button { copy("supercut", "Supercut copied") } label: { Label("Copy the supercut", systemImage: "scissors") }
                    .disabled(controller.lenses[.supercut]?.minutes == nil)
                Button { copy("outline", "Outline copied") } label: { Label("Copy the outline", systemImage: "list.bullet.indent") }
                    .disabled(controller.lenses[.outline]?.minutes == nil)
                Button { copy("article", "Article copied") } label: { Label("Copy as Markdown", systemImage: "doc.text") }
            }
            Button { saveToObsidian() } label: { Label("Save to Obsidian", systemImage: "diamond") }
            if let url = record?.url {
                Button { controller.link = url } label: { Label("Open the original", systemImage: "safari") }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    /// A soft fade at the top, so text never runs straight into the status bar.
    private func topShade(_ proxy: GeometryProxy) -> some View {
        LinearGradient(
            stops: [.init(color: palette.bg, location: 0), .init(color: palette.bg.opacity(0.85), location: 0.45), .init(color: palette.bg.opacity(0), location: 1)],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: proxy.safeAreaInsets.top + (controller.chromeHidden ? 8 : 58))
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .opacity(shown ? 1 : 0)
    }

    private func bottom(_ proxy: GeometryProxy) -> some View {
        VStack(spacing: 10) {
            if let toast = controller.toast {
                ToastView(toast: toast) { action in
                    if action == "top" { controller.send("top") }
                    controller.toast = nil
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            // Everything below steps aside with the chrome while you read down.
            VStack(spacing: 10) {
                if shown, controller.meter.finished, let next = upNext, !controller.ai.working {
                    UpNext(record: next) { openArticle(next.id) }
                        .padding(.horizontal, 16)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if shown {
                    ReaderStatus(
                        ai: controller.ai,
                        signingIn: account.signingIn,
                        quiet: onboardLater,
                        onSignIn: signIn,
                        onRead: { force in controller.send("read", ["force": force]) },
                        onLater: { onboardLater = true }
                    )
                    .padding(.horizontal, 16)
                    LensBar(
                        lens: controller.lens,
                        info: controller.lenses,
                        onSelect: { lens in controller.setLens(lens) },
                        onUnavailable: { _ in sheet = .notes },
                        onXray: { on in controller.send("xray", ["on": on]) }
                    )
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 14)
                }
            }
            .offset(y: controller.chromeHidden ? 220 : 0)
            .opacity(controller.chromeHidden ? 0 : 1)
        }
        .padding(.bottom, max(8, proxy.safeAreaInsets.bottom > 0 ? 2 : 12))
        .animation(.spring(duration: 0.4, bounce: 0.12), value: controller.ai)
    }

    /// What to read after this: the newest piece not read yet.
    private var upNext: ArticleRecord? {
        library.reading.first { $0.id != id && $0.state == .ready }
    }

    @ViewBuilder
    private var placeholder: some View {
        if let record, record.state == .failed {
            VStack(spacing: 14) {
                Text("No article here")
                    .font(.serif(28, weight: .semibold, relativeTo: .title))
                    .foregroundStyle(palette.ink)
                Text(record.failure ?? "Spine couldn’t find a piece of writing on this page.")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.ink2)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button("Try again") { library.find(record.id) }
                        .buttonStyle(.glassProminent)
                    Button("Open in Safari") { controller.link = record.url }
                        .buttonStyle(.glass)
                }
                .padding(.top, 6)
            }
            .padding(32)
        } else {
            VStack(spacing: 18) {
                SpineMark()
                    .frame(width: 52, height: 52)
                Text(record?.state == .finding ? "Finding the article…" : "Opening…")
                    .font(.serif(17, relativeTo: .body))
                    .foregroundStyle(palette.ink2)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: ReaderSheet) -> some View {
        switch sheet {
        case .appearance:
            AppearanceSheet()
                .presentationDetents([.height(300)])
                .presentationBackgroundInteraction(.enabled(upThrough: .height(300)))
                .presentationDragIndicator(.visible)
        case .notes:
            NotesSheet(
                ai: controller.ai,
                lens: controller.lens,
                onSignIn: { self.sheet = nil; signIn() },
                onRead: { force in self.sheet = nil; controller.send("read", ["force": force]) },
                onStop: { controller.send("stop") },
                onToggleAll: { self.sheet = nil; controller.send("toggleAll") }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        case .contents:
            ContentsLoader(controller: controller, title: record?.title ?? "") { index in
                self.sheet = nil
                controller.send("jump", ["index": index])
            } onTop: {
                self.sheet = nil
                controller.send("top")
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: Actions

    private func signIn() {
        Task {
            do {
                AppGroup.defaults.set(true, forKey: "consent")
                try await account.signIn()
                ChatGPTWelcome.shared.showIfFirst()
            } catch SignInError.cancelled {
                // The reader closed the sheet.
            } catch {
                signInError = error.localizedDescription
            }
            controller.send("access", access)
        }
    }

    private func copy(_ kind: String, _ message: String) {
        Task {
            let text = await controller.exportText(kind)
            guard !text.isEmpty else { return }
            UIPasteboard.general.string = text
            Haptics.tap("success")
            controller.showToast(Toast(message: message))
        }
    }

    private func saveToObsidian() {
        Task {
            let note = await controller.exportText("obsidian")
            guard !note.isEmpty else { return }
            let name = (record?.title ?? "Spine")
                .replacingOccurrences(of: "[\\\\/:*?\"<>|#^\\[\\]]", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            var parts = URLComponents(string: "obsidian://new")!
            parts.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "content", value: note)]
            if let url = parts.url, UIApplication.shared.canOpenURL(url) {
                await UIApplication.shared.open(url)
            } else {
                UIPasteboard.general.string = note
                controller.showToast(Toast(message: "Obsidian isn’t on this phone. The note is copied instead."))
            }
        }
    }
}

/// Asks the reader for fresh contents each time the sheet opens.
private struct ContentsLoader: View {
    let controller: ReaderController
    let title: String
    let onJump: (Int) -> Void
    let onTop: () -> Void
    @State private var sections: [SectionEntry]?

    var body: some View {
        ContentsSheet(title: title, sections: sections ?? controller.sections, onJump: onJump, onTop: onTop)
            .task { sections = await controller.contents() }
    }
}

/// At the end of a piece: the next one, a tap away.
private struct UpNext: View {
    let record: ArticleRecord
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Finished · Up next").kicker()
                    Text(record.title)
                        .font(.serif(17, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "arrow.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.bg)
                    .frame(width: 34, height: 34)
                    .background(palette.ink, in: Circle())
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: 440)
            .glassEffect(.regular, in: .capsule)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Up next: \(record.title)")
    }
}

struct ToastView: View {
    let toast: Toast
    let onAction: (String?) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            Text(toast.message)
                .font(.system(size: 14, weight: .medium))
            if let label = toast.label {
                Button(label) { onAction(toast.action) }
                    .font(.system(size: 14, weight: .semibold))
                    .underline()
            }
        }
        .foregroundStyle(palette.bg)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(palette.ink, in: Capsule())
        .shadow(color: palette.shadow, radius: 16, y: 8)
    }
}
