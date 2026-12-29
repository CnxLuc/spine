import SwiftUI

/// Who reads, how, and what leaves the phone.
struct SettingsView: View {
    @Environment(ReaderSettings.self) private var settings
    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var signInError: String?
    @State private var confirmSignOut = false
    @State private var signOutUnconfirmed = false
    @State private var introducing = false
    @AppStorage("consent", store: AppGroup.defaults) private var consent = false
    @AppStorage("bookChatConsent", store: AppGroup.defaults) private var chatConsent = false

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                LibrarySyncSection()
                SharingSection()
                SiteSignInsSection()

                Section {
                    if account.signedIn {
                        HStack(spacing: 12) {
                            Image(decorative: "ChatGPTLogo").resizable().frame(width: 22, height: 22).foregroundStyle(palette.ink)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.name.isEmpty ? "ChatGPT" : account.name)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(palette.ink)
                                if !account.email.isEmpty {
                                    Text(account.email).font(.subheadline).foregroundStyle(palette.ink2)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        if account.planRefused {
                            // OpenAI turned this account's plan down: Spine isn't using it.
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Spine needs ChatGPT Plus or Pro").font(.body).foregroundStyle(palette.ink)
                                Text("This account’s plan can’t be used in apps like Spine. To read with ChatGPT, sign out, then sign in with Plus or Pro.")
                                    .font(.footnote)
                                    .foregroundStyle(palette.ink2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 2)
                        } else {
                            AdaptiveStack {
                                Text("Using ChatGPT plan").foregroundStyle(palette.ink)
                                Spacer()
                                Link("Manage usage", destination: ChatGPTAccount.manageUsage)
                                    .foregroundStyle(palette.accent)
                            }
                            if !account.models.isEmpty {
                                Picker("Model", selection: Binding(
                                    get: { account.chosenModel ?? account.models.first?.slug ?? "" },
                                    set: { account.chosenModel = $0 }
                                )) {
                                    ForEach(account.models) { model in Text(model.name).tag(model.slug) }
                                }
                                .foregroundStyle(palette.ink)
                            }
                        }
                        Button("Sign out of ChatGPT", role: .destructive) { confirmSignOut = true }
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(account.lapsed ? "Sign in to ChatGPT again" : "Use your ChatGPT plan")
                                .font(.headline)
                                .foregroundStyle(palette.ink)
                            Text(account.lapsed
                                ? "ChatGPT signed Spine out. Sign in again to keep reading on your ChatGPT Plus or Pro plan."
                                : "ChatGPT picks the sentences that carry each piece, folds the rest and writes a note for each section. Reading uses your ChatGPT Plus or Pro plan, with nothing extra to pay. ChatGPT Free can’t be used.")
                                .font(.subheadline)
                                .foregroundStyle(palette.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                            // Signing in here agrees to sending, so the
                            // reader's card that asks never shows.
                            Text("Once you sign in, Spine sends OpenAI’s ChatGPT the text you open. Book chats also send your questions and marks.")
                                .font(.subheadline)
                                .foregroundStyle(palette.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                            ContinueWithChatGPT(busy: account.signingIn) { signIn() }
                        }
                        .padding(.vertical, 6)
                    }
                } header: {
                    Text("Who reads")
                } footer: {
                    // Signed in, what goes to ChatGPT is said once, under
                    // Reading, as the switches there have it.
                    Text("Your sign-in stays in this \(DeviceCopy.noun)’s Keychain.")
                }

                ReadingSettingsSection(consent: $consent)

                AssistantSection()

                Section("Reading ideas") {
                    Toggle("Accent the key sentences", isOn: $settings.emphasis)
                    Toggle("Bridges in folded text", isOn: $settings.bridges)
                    Toggle("Group lists other ways", isOn: $settings.regroup)
                    Toggle("Lists as cards", isOn: $settings.cards)
                }

                Section("Appearance") {
                    Picker("Theme", selection: $settings.theme) {
                        ForEach(ThemeChoice.allCases) { theme in Text(theme.label).tag(theme) }
                    }
                    Picker("Font", selection: $settings.font) {
                        ForEach(ReaderFont.allCases) { font in Text(font.label).tag(font) }
                    }
                    Stepper(value: $settings.size, in: ReaderSettings.sizes) {
                        AdaptiveStack {
                            Text("Text size")
                            Spacer()
                            Text("\(settings.size)").foregroundStyle(palette.ink2).monospacedDigit()
                        }
                    }
                    Picker("Spacing", selection: $settings.leading) {
                        ForEach(Leading.allCases) { leading in Text(leading.label).tag(leading) }
                    }
                    Picker("Column width", selection: $settings.width) {
                        ForEach(ReaderWidth.allCases) { width in Text(width.label).tag(width) }
                    }
                    Picker(DeviceCopy.wideLayoutTitle, selection: $settings.duoLayout) {
                        ForEach(DuoReadingMode.allCases) { mode in Text(mode.label).tag(mode) }
                    }
                }

                Section {
                    Text("The reading ideas come from Tareq Ismail’s Reading Long Form, episode 2 of Interfaces that think. Spine takes them from one essay to any article.")
                        .font(.subheadline)
                        .foregroundStyle(palette.ink2)
                    Button("Show introduction") { introducing = true }
                    Link("Interfaces that think", destination: URL(string: "https://tareqistyping.com/interfaces-that-think/")!)
                    Link("Spine’s website", destination: URL(string: "https://cnxluc.github.io/spine/")!)
                    Link("Privacy", destination: URL(string: "https://cnxluc.github.io/spine/privacy.html")!)
                    Link("Source code", destination: URL(string: "https://github.com/CnxLuc/spine")!)
                } header: {
                    Text("About")
                } footer: {
                    Text("Spine \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""). Set in Newsreader (SIL Open Font License). Articles found with Mozilla’s Readability.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.bg.ignoresSafeArea())
            .tint(palette.accent)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            // An alert, not a dialog: iOS anchors a dialog's bubble to the
            // form, over the account, with no Cancel.
            .alert("Sign out of ChatGPT?", isPresented: $confirmSignOut) {
                Button("Sign out", role: .destructive) {
                    Task { signOutUnconfirmed = !(await account.signOut()) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Notes Spine already saved stay. New articles won’t be read until you sign in again.")
            }
            .alert("Couldn’t sign in", isPresented: Binding(get: { signInError != nil }, set: { if !$0 { signInError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(signInError ?? "")
            }
            .alert("Signed out on this \(DeviceCopy.modelName)", isPresented: $signOutUnconfirmed) {
                // Where ChatGPT lists the apps that use the plan.
                Button("Open ChatGPT settings") { openURL(ChatGPTAccount.manageUsage) }
                Button("OK", role: .cancel) {}
            } message: {
                Text("ChatGPT didn’t confirm it ended Spine’s session. To be sure, disconnect \(DeviceCopy.appName) in ChatGPT’s settings.")
            }
        }
        .chatGPTWelcome(over: .settings, palette: palette)
        .fullScreenCover(isPresented: $introducing) {
            OnboardingView(replay: true) { introducing = false }
                .environment(\.palette, palette)
                .preferredColorScheme(palette.colorScheme)
        }
    }

    private func signIn() {
        Task {
            do {
                consent = true
                chatConsent = true
                try await account.signIn()
                ChatGPTWelcome.shared.showIfFirst(over: .settings)
            } catch SignInError.cancelled {
            } catch {
                signInError = error.localizedDescription
            }
        }
    }
}

struct ReadingSettingsSection: View {
    @Environment(ReaderSettings.self) private var settings
    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.palette) private var palette
    @Environment(ReadingSpeedStore.self) private var speeds
    @State private var confirmReset = false
    @Binding var consent: Bool
    @AppStorage("bookMapConsent", store: AppGroup.defaults) private var bookMapConsent = false

    var body: some View {
        @Bindable var settings = settings
        Section {
            let refused = account.planRefused
            Toggle("Allow reading with ChatGPT", isOn: refused ? .constant(false) : $consent)
                .accessibilityIdentifier("Send articles to ChatGPT")
                .onChange(of: consent) { if !consent { bookMapConsent = false } }
                .disabled(refused)
            Toggle("Allow book mapping", isOn: refused || !consent ? .constant(false) : $bookMapConsent)
                .disabled(!consent || refused)
            Toggle("Read automatically", isOn: refused ? .constant(false) : $settings.autoRead)
                .accessibilityIdentifier("Read with ChatGPT when I open an article")
                .disabled(!consent || refused)
            Picker("Start in", selection: $settings.lens) {
                ForEach(Lens.allCases) { lens in Text(lens.label).tag(lens) }
            }
            Stepper(value: $settings.minWords, in: 0...3000, step: 100) {
                AdaptiveStack {
                    Text("Skip pieces under")
                    Spacer()
                    Text(settings.minWords == 0 ? "Never skip" : "\(settings.minWords) words")
                        .foregroundStyle(palette.ink2)
                        .monospacedDigit()
                }
            }
            Toggle("Learn my reading speed", isOn: $settings.learnReadingSpeed)
            if settings.learnReadingSpeed { pace }
        } header: {
            Text("Reading")
        } footer: {
            if let sending { Text(sending) }
        }
        .alert("Reset reading speed?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { speeds.reset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Spine will start from the average reading pace again and learn from your next reads.")
        }
    }

    /// What Spine has learned so far, and a way to start over.
    @ViewBuilder private var pace: some View {
        let estimate = speeds.estimate
        if estimate.personalized {
            AdaptiveStack {
                Text("Reading speed")
                Spacer()
                Text("\(estimate.roundedAccountWpm) words/min")
                    .foregroundStyle(palette.ink2)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        } else {
            Text("Learning as you read (starting at \(Int(ReadingSpeed.defaultWPM)) words/min)")
                .font(.footnote)
                .foregroundStyle(palette.ink2)
        }
        if estimate.sampleCount > 0 {
            Button("Reset reading speed", role: .destructive) { confirmReset = true }
        }
    }

    private var sending: String? {
        if !account.signedIn { return nil }
        if account.planRefused { return "Spine sends nothing to ChatGPT while your plan can’t be used." }
        if !consent { return "Spine sends nothing to ChatGPT until you give permission." }
        if !settings.autoRead { return "Spine sends articles or book text to ChatGPT only when you ask." }
        return bookMapConsent
            ? "Spine sends ChatGPT the articles and chapters you open, and excerpts to map your books. Book chats send passages, your questions and marks."
            : "Spine sends ChatGPT the articles you open. Book mapping adds chapters and excerpts. Book chats send passages, your questions and marks."
    }
}

private struct LibrarySyncSection: View {
    @Environment(\.palette) private var palette
    private let sync = LibrarySync.shared
    @State private var code = ""
    @State private var confirmDisconnect = false

    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Section {
            if sync.connected {
                Label("Sync is on", systemImage: "checkmark.icloud")
                    .foregroundStyle(palette.ink)
                Button("Sync now") { sync.refresh() }.disabled(sync.busy)
                Button("Disconnect this \(DeviceCopy.modelName)", role: .destructive) { confirmDisconnect = true }
            } else {
                TurnOnSyncButton()
                Text("Already syncing on another device? Copy the pairing code from Spine’s settings there and paste it here instead.")
                    .font(.subheadline)
                    .foregroundStyle(palette.ink2)
                HStack {
                    SecureField("Private pairing code", text: $code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(pair)
                    PasteButton(payloadType: String.self) { values in
                        if let first = values.first { code = first }
                    }
                    .labelStyle(.titleOnly)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(palette.solidAccent)
                }
                .disabled(sync.busy || sync.turningOn)
                Button("Pair this \(DeviceCopy.modelName)", action: pair)
                    .disabled(trimmedCode.isEmpty || sync.busy || sync.turningOn)
            }
            if !sync.status.isEmpty {
                Text(sync.status).font(.footnote).foregroundStyle(palette.ink2)
            }
        } header: {
            Text("Library sync")
        } footer: {
            Text("Articles, highlights, reading progress and speed sync encrypted automatically. Deleting an article removes it on paired devices.")
        }
        .alert("Disconnect this \(DeviceCopy.modelName)?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { sync.disconnect() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your articles and highlights will stay on this \(DeviceCopy.modelName). To sync with the same library again, you’ll need its pairing code. If no other device has it, copy it first, under Assistant (MCP).")
        }
        .onChange(of: sync.connected) { if sync.connected { code = "" } }
    }

    private func pair() {
        guard !trimmedCode.isEmpty, !sync.busy else { return }
        sync.pair(trimmedCode)
    }
}

/// Starts a library on Spine's server, for someone with no code to paste.
private struct TurnOnSyncButton: View {
    @Environment(Library.self) private var library
    private let sync = LibrarySync.shared

    var body: some View {
        Button {
            Task { await sync.turnOn { try await library.newPairingCode() } }
        } label: {
            Label(sync.turningOn || sync.busy ? "Turning on sync…" : "Turn on sync", systemImage: "icloud")
        }
        .disabled(sync.busy || sync.turningOn)
    }
}

private struct AssistantSection: View {
    @Environment(\.palette) private var palette
    private let sync = LibrarySync.shared
    private let address = "https://read-with-spine.vercel.app/api/mcp"
    private let guide = URL(string: "https://cnxluc.github.io/spine/assistant.html")!
    /// For an assistant that can run commands or use a browser. It never holds the code.
    private let request = "Connect yourself to my Spine reading library. Follow the steps at https://cnxluc.github.io/spine/llms.txt and do as much as you can for me. When Spine asks for my pairing code, let me paste it into the sign-in page myself. Don’t ask me to send it in this chat."
    private enum CopyTarget { case address, code, request }
    @State private var copied: CopyTarget?
    @State private var feedbackID = 0

    var body: some View {
        @Bindable var presence = ReadingPresence.shared
        Section {
            Button {
                UIPasteboard.general.string = address
                confirm(.address)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label(copied == .address ? "Copied" : "Copy MCP address",
                          systemImage: copied == .address ? "checkmark" : "doc.on.doc")
                    Text(verbatim: address)
                        .font(.footnote)
                        .foregroundStyle(palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 3)
            }
            if sync.connected {
                Toggle("Share open screen", isOn: $presence.sharingEnabled)
                    .foregroundStyle(palette.ink)
                Button {
                    guard let code = sync.pairingCodeForCopy() else { return }
                    // Not only here: Apple's Universal Clipboard takes it to
                    // the person's own computer, where most assistants sign in.
                    UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: code]],
                        options: [.expirationDate: Date().addingTimeInterval(600)])
                    confirm(.code)
                } label: {
                    Label(copied == .code ? "Copied (expires in 10 min)" : "Copy pairing code",
                          systemImage: copied == .code ? "checkmark" : "doc.on.doc")
                }
            } else {
                TurnOnSyncButton()
                Text(sync.status.isEmpty ? "Your assistant reads your synced library, so turn on sync first." : sync.status)
                    .font(.footnote)
                    .foregroundStyle(palette.ink2)
            }
            Button {
                UIPasteboard.general.string = request
                confirm(.request)
            } label: {
                Label(copied == .request ? "Copied" : "Copy instructions for your assistant",
                      systemImage: copied == .request ? "checkmark" : "text.bubble")
            }
            Link(destination: guide) { Label("See the setup guide", systemImage: "book") }
        } header: {
            Text("Assistant (MCP)")
        } footer: {
            Text("Add the address above to Claude or another assistant that takes MCP servers. When it asks you to sign in, paste your pairing code. Keep the code private: anyone with it can read and change your library. Your assistant can see what’s on your screen, or the last page you had open after you leave Spine or lock your \(DeviceCopy.modelName), read your synced library and add highlights or notes.")
        }
        .task(id: feedbackID) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
        }
    }

    private func confirm(_ target: CopyTarget) {
        Haptics.tap("soft")
        copied = target
        feedbackID += 1
    }
}

/// The name on the pages this device shares.
private struct SharingSection: View {
    @Environment(ReaderSettings.self) private var settings

    var body: some View {
        Section {
            TextField("Your name", text: Binding(get: { settings.shareName ?? "" }, set: { settings.shareName = $0 }))
                .textContentType(.givenName)
                .submitLabel(.done)
        } header: {
            Text("Sharing")
        } footer: {
            Text("Your name shows at the top of the articles you share. A Spine link opens in any browser, with ChatGPT’s notes in place and without your highlights. Anyone who has the link can read it, until you stop sharing in the article’s … menu.")
        }
    }
}

/// On-device WebKit sign-ins for subscriber publications (such as Financial Times).
private struct SiteSignInsSection: View {
    @Environment(\.palette) private var palette
    private let session = SiteSession.shared
    @State private var browserTarget: SiteBrowserTarget?
    @State private var addingSite = false
    @State private var siteAddress = ""
    @State private var confirmSignOutAll = false

    private static let ftLoginURL = URL(string: "https://accounts.ft.com/login?location=https%3A%2F%2Fwww.ft.com%2F")!

    var body: some View {
        Section {
            ForEach(session.sites, id: \.self) { site in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(SiteSession.displayName(for: site))
                            .font(.body)
                            .foregroundStyle(palette.ink)
                        if SiteSession.displayName(for: site) != site {
                            Text(site)
                                .font(.caption)
                                .foregroundStyle(palette.ink3)
                        }
                    }
                    Spacer()
                    Text("Signed in")
                        .font(.footnote)
                        .foregroundStyle(palette.ink3)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button("Sign out", role: .destructive) {
                        Task { await session.signOut(site: site) }
                    }
                }
            }

            if !session.sites.contains("ft.com") {
                Button {
                    browserTarget = SiteBrowserTarget(url: Self.ftLoginURL, siteName: "Financial Times")
                } label: {
                    Label("Sign in to Financial Times", systemImage: "newspaper")
                }
            }

            Button {
                siteAddress = ""
                addingSite = true
            } label: {
                Label("Sign in to a site…", systemImage: "globe")
            }

            if !session.sites.isEmpty {
                Button("Sign out of all sites", role: .destructive) {
                    confirmSignOutAll = true
                }
            }
        } header: {
            Text("Site sign-ins")
        } footer: {
            Text("Sign in once to publications you subscribe to so links shared from their apps open in full. Cookies stay on this \(DeviceCopy.noun) only. Spine never sees your password, and sign-ins don’t sync.")
        }
        .alert("Sign in to a site", isPresented: $addingSite) {
            TextField("e.g. ft.com or economist.com", text: $siteAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Open") { openCustomSite() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter the website of a publication you subscribe to.")
        }
        .alert("Sign out of all sites?", isPresented: $confirmSignOutAll) {
            Button("Sign out", role: .destructive) {
                Task { await session.signOutAll() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Articles already saved stay in your library. Future subscriber links will ask you to sign in again.")
        }
        .fullScreenCover(item: $browserTarget) { target in
            SiteBrowser(target: target)
                .environment(\.palette, palette)
                .preferredColorScheme(palette.colorScheme)
        }
    }

    private func openCustomSite() {
        guard let url = Links.first(in: siteAddress) else { return }
        browserTarget = SiteBrowserTarget(url: url)
    }
}
