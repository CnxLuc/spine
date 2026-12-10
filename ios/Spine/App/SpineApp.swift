import SwiftUI

@main
struct SpineApp: App {
    @Environment(\.scenePhase) private var phase

    init() {
        // iOS keeps the Keychain when an app is deleted, but not its settings,
        // so the ChatGPT sign-in would outlive a reinstall. The first launch
        // after installing starts signed out. An existing install, updated,
        // has been through the onboarding and stays signed in.
        let defaults = AppGroup.defaults
        if !defaults.bool(forKey: "installed") {
            if !defaults.bool(forKey: "onboarded") { ChatGPTAccount.forgetEarlierInstall() }
            defaults.set(true, forKey: "installed")
        }
        Debug.prepare()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(Library.shared)
                .environment(ReaderSettings.shared)
                .environment(ChatGPTAccount.shared)
        }
        .onChange(of: phase) {
            switch phase {
            case .active: Library.shared.importInbox()
            case .background: Library.shared.saveNow()
            default: break
            }
        }
    }
}

struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(ReaderSettings.self) private var settings
    @Environment(\.colorScheme) private var scheme
    @State private var path: [String] = []
    @Namespace private var zoom
    @AppStorage("onboarded", store: AppGroup.defaults) private var onboarded = false

    var body: some View {
        let palette = settings.palette(scheme)
        NavigationStack(path: $path) {
            LibraryView(path: $path, zoom: zoom)
                .navigationDestination(for: String.self) { id in
                    // One reader per article: going straight to the next one
                    // makes a new reader rather than reusing this one.
                    ReaderView(id: id)
                        .id(id)
                        .navigationTransition(.zoom(sourceID: id, in: zoom))
                }
        }
        .environment(\.palette, palette)
        .environment(\.openArticle) { id in
            // Straight from one article to the next, without the library in between.
            path = [id]
        }
        .tint(palette.ink)
        .preferredColorScheme(settings.theme == .auto ? nil : palette.colorScheme)
        .fullScreenCover(isPresented: Binding(get: { !onboarded }, set: { onboarded = !$0 })) {
            OnboardingView { onboarded = true }
                .environment(\.palette, palette)
        }
        .chatGPTWelcome(over: .app, palette: palette)
        .onOpenURL { url in handle(url) }
        .task {
            // A reader kept warm, once there's a window to put it in.
            ReaderPool.prewarm()
            library.importInbox()
            if let id = Debug.openOnLaunch(library) { path = [id] }
        }
    }

    /// spine://open?url=… adds an article and opens it, for Shortcuts and links.
    private func handle(_ url: URL) {
        guard url.scheme == "spine" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let address = items.first(where: { $0.name == "url" })?.value, let target = Links.first(in: address) {
            let record = library.add(url: target)
            path = [record.id]
        } else {
            library.importInbox()
        }
    }
}

private struct OpenArticleKey: EnvironmentKey {
    static let defaultValue: (String) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Opens an article in the reader, in place of whatever is open.
    var openArticle: (String) -> Void {
        get { self[OpenArticleKey.self] }
        set { self[OpenArticleKey.self] = newValue }
    }
}

/// Launch options for testing in the simulator, in debug builds only:
///
///   -SpineReset YES            start from nothing
///   -SpineOnboarded YES        skip the first-run screens
///   -SpineAdd "<url> <url>"    add articles
///   -SpineOpen first|<id>      open an article straight away
///   -SpineLens <lens>          start in a lens
///   -SpineTheme <theme>        use a theme
///   -SpineRetryHold <seconds>  keep “Finding the article…” up this long
///                              after Try again on a page that fails at once
enum Debug {
    static func prepare() {
        #if DEBUG
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "SpineReset") {
            Library.shared.erase()
            Keychain.delete("record")
            for key in ["onboarded", "consent", "chatgptWelcomed", "onboardLater"] { AppGroup.defaults.removeObject(forKey: key) }
            // The look too: a journey that left Night, size 21 and Supercut
            // behind gave every later one its look (final journeys, 54b1ee7).
            ReaderSettings.shared.reset()
        }
        if let onboarded = defaults.object(forKey: "SpineOnboarded") as? String {
            AppGroup.defaults.set(onboarded == "YES" || onboarded == "1", forKey: "onboarded")
        }
        if let consent = defaults.object(forKey: "SpineConsent") as? String {
            AppGroup.defaults.set(consent == "YES" || consent == "1", forKey: "consent")
        }
        if let lens = defaults.string(forKey: "SpineLens").flatMap(Lens.init(rawValue:)) { ReaderSettings.shared.lens = lens }
        if let theme = defaults.string(forKey: "SpineTheme").flatMap(ThemeChoice.init(rawValue:)) { ReaderSettings.shared.theme = theme }
        if let size = defaults.object(forKey: "SpineSize") as? String, let value = Int(size) { ReaderSettings.shared.size = value }
        // Several addresses, separated by spaces, oldest first.
        for address in (defaults.string(forKey: "SpineAdd") ?? "").split(separator: " ") {
            if let url = URL(string: String(address)) { Library.shared.add(url: url) }
        }
        #endif
    }

    /// How long Try again keeps “Finding the article…” up on a page that
    /// fails again at once: 2 seconds, or longer for a UI test that looks
    /// for it on a slow runner.
    static var retryHold: Duration {
        #if DEBUG
        if let seconds = UserDefaults.standard.string(forKey: "SpineRetryHold").flatMap(Double.init) { return .seconds(seconds) }
        #endif
        return .seconds(2)
    }

    static func openOnLaunch(_ library: Library) -> String? {
        #if DEBUG
        guard let target = UserDefaults.standard.string(forKey: "SpineOpen") else { return nil }
        if target == "first" { return library.reading.first?.id ?? library.articles.first?.id }
        return library.record(target)?.id
        #else
        return nil
        #endif
    }
}
