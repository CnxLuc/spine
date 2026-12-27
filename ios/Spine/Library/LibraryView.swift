import SwiftUI

private enum Shelf: String, CaseIterable, Identifiable {
    case all = "All", articles = "Articles", books = "Books"
    var id: Self { self }

    func includes(_ record: ArticleRecord) -> Bool {
        self == .all || record.isBook == (self == .books)
    }
}

/// The articles you've saved, on the same paper as the page: the one you're in
/// the middle of first, then everything waiting, then what you've finished.
/// As a list, or as a gallery of covers.
struct LibraryView: View {
    var selectedID: String? = nil
    var directOpenCount: Int = 0
    let onImport: () -> Void
    let onShare: (String) -> Void
    let onSelect: (String) -> Void

    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage(LibraryLayout.key, store: LibraryLayout.store) private var layout = LibraryLayout.list
    @State private var shelf = Shelf.all
    @State private var importAfterDismissal = false
    @State private var adding = false
    @State private var settingsShown = false
    @State private var showFinished = false

    var body: some View {
        GeometryReader { proxy in
            let totalHeight = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
            let compactHeight = totalHeight > 0 && totalHeight < 720
            let wideCard = proxy.size.width >= 560

            Group {
                if library.articles.isEmpty {
                    EmptyLibrary(onAdd: { adding = true }, onPaste: add, onSample: addSample, onImport: onImport)
                } else if layout == .gallery {
                    gallery(compactHeight: compactHeight, width: proxy.size.width)
                        .transition(.opacity)
                } else {
                    list(compactHeight: compactHeight, wideCard: wideCard)
                        .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.3), value: layout)
        }
        .background(palette.bg.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if let removed = library.removed {
                HStack(spacing: 14) {
                    Text("Deleted “\(removed.title)”")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Button("Undo") {
                        withAnimation(.spring(duration: 0.35)) { library.undoRemove() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .underline()
                }
                .foregroundStyle(palette.bg)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(palette.ink, in: Capsule())
                .shadow(color: palette.shadow, radius: 16, y: 8)
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.spring(duration: 0.35), value: library.removed?.id)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { settingsShown = true } label: { Label("Settings", systemImage: "gearshape") }
                    .labelStyle(.titleAndIcon)
                    .accessibilityLabel("Settings")
                    .keyboardShortcut(",", modifiers: .command)
            }
            if !library.articles.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.selection()
                        layout = layout.other
                    } label: {
                        Image(systemName: layout.other.symbol).contentTransition(.symbolEffect(.replace))
                    }
                    .accessibilityLabel(layout.other.label)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add a link")
                    .keyboardShortcut("n", modifiers: .command)
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .onChange(of: library.books.isEmpty) { _, empty in
            if empty { shelf = .all }
        }
        .onChange(of: directOpenCount) {
            adding = false
            settingsShown = false
        }
        .sheet(isPresented: $adding, onDismiss: {
            if importAfterDismissal {
                importAfterDismissal = false
                onImport()
            }
        }) {
            AddLinkSheet(onAdd: add) {
                importAfterDismissal = true
                adding = false
            }
                .environment(\.palette, palette)
                .preferredColorScheme(palette.colorScheme)
        }
        .sheet(isPresented: $settingsShown) {
            SettingsView()
                .environment(\.palette, palette)
                .preferredColorScheme(palette.colorScheme)
        }
    }

    /// Whether the open piece shows next to the library, which then marks it.
    /// A split view tells its own sidebar that it's compact, even on an iPad,
    /// so this asks the window.
    private var besideReader: Bool {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.traitCollection.horizontalSizeClass == .regular
    }

    private func list(compactHeight: Bool, wideCard: Bool) -> some View {
        let current = shelf == .books ? nil : library.currentArticle
        let book = shelf == .articles ? nil : library.currentBook
        let remaining = library.reading.filter { shelf.includes($0) && $0.id != current?.id && $0.id != book?.id }
        let active = shelf == .books ? remaining.filter(\.inProgress) : []
        let waiting = shelf == .books ? remaining.filter { !$0.inProgress } : remaining
        let finished = library.finished.filter(shelf.includes)
        let highlightSelection = besideReader
        return List {
            header(compactHeight: compactHeight)
                .listRowInsets(EdgeInsets(top: 4, leading: 22, bottom: 10, trailing: 22))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            if !library.books.isEmpty {
                shelves
                    .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 10, trailing: 18))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            if let book {
                Button { open(book.id) } label: {
                    ContinueBookCard(record: book, selected: highlightSelection && selectedID == book.id)
                }
                .buttonStyle(CardPress())
                .contextMenu { menu(book) }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            if let current {
                Button { open(current.id) } label: {
                    ContinueCard(
                        record: current,
                        compactHeight: compactHeight,
                        wide: wideCard,
                        selected: highlightSelection && selectedID == current.id
                    )
                }
                .buttonStyle(CardPress())
                .contextMenu { menu(current) }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 18, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            if !active.isEmpty {
                sectionTitle("Also reading")
                ForEach(active) { record in row(record, selected: highlightSelection && selectedID == record.id) }
            }
            if !waiting.isEmpty {
                sectionTitle(shelf == .books ? "Unread" : current == nil && book == nil ? "To read" : "Up next")
                ForEach(waiting) { record in row(record, selected: highlightSelection && selectedID == record.id) }
            }

            if !finished.isEmpty {
                finishedToggle(finished.count)
                    .listRowInsets(EdgeInsets(top: 26, leading: 22, bottom: 6, trailing: 22))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                if showFinished {
                    ForEach(finished) { record in row(record, selected: highlightSelection && selectedID == record.id) }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .modifier(SyncPullToRefresh(enabled: LibrarySync.shared.connected))
        .animation(.spring(duration: 0.4), value: library.articles)
    }

    /// The same shelves as covers: what's under way, what's waiting, then
    /// what's finished.
    private func gallery(compactHeight: Bool, width: CGFloat) -> some View {
        let sections = GallerySections(library.reading.filter(shelf.includes))
        let finished = library.finished.filter(shelf.includes)
        let columns = GalleryLayout.columns(width: width, accessibilitySize: type.isAccessibilitySize)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Where the list has them, so the title stays put between the two.
                header(compactHeight: compactHeight)
                    .padding(EdgeInsets(top: 4, leading: 22, bottom: 10, trailing: 22))
                if !library.books.isEmpty {
                    shelves.padding(EdgeInsets(top: 4, leading: 18, bottom: 10, trailing: 18))
                }
                if !sections.active.isEmpty {
                    galleryTitle("Reading")
                    grid(sections.active, columns)
                }
                if !sections.waiting.isEmpty {
                    galleryTitle(sections.waitingTitle(books: shelf == .books))
                    grid(sections.waiting, columns)
                }
                if !finished.isEmpty {
                    finishedToggle(finished.count)
                        .padding(EdgeInsets(top: 16, leading: 22, bottom: 12, trailing: 22))
                    if showFinished { grid(finished, columns).transition(.opacity) }
                }
            }
            .padding(.bottom, 14)
        }
        .modifier(SyncPullToRefresh(enabled: LibrarySync.shared.connected))
        .animation(.spring(duration: 0.4), value: library.articles)
    }

    private func galleryTitle(_ title: String) -> some View {
        Text(title)
            .kicker()
            .accessibilityAddTraits(.isHeader)
            .padding(EdgeInsets(top: 16, leading: 22, bottom: 12, trailing: 22))
    }

    private func grid(_ records: [ArticleRecord], _ columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: GalleryLayout.rowSpacing) {
            ForEach(records) { record in
                let selected = besideReader && selectedID == record.id
                if record.inboxBookID != nil {
                    FailedBookGalleryCard(record: record)
                } else {
                    Button { open(record.id) } label: {
                        if record.isBook { BookGalleryCard(record: record, selected: selected) }
                        else { ArticleGalleryCard(record: record, selected: selected) }
                    }
                    .buttonStyle(CardPress())
                    .contextMenu { menu(record) }
                }
            }
        }
        .padding(.horizontal, GalleryLayout.margin)
        .padding(.bottom, 14)
    }

    private var shelves: some View {
        SegmentRow(options: Shelf.allCases, selection: $shelf) { item in
            Text(item.rawValue).font(.footnote.weight(.semibold))
        }
    }

    private func finishedToggle(_ count: Int) -> some View {
        Button {
            withAnimation(.spring(duration: 0.35)) { showFinished.toggle() }
        } label: {
            HStack {
                Text("Finished · \(count)").kicker()
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.ink3)
                    .rotationEffect(.degrees(showFinished ? 0 : -90))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func header(compactHeight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Spine")
                .font(.serif(compactHeight ? 32 : 38, weight: .semibold, relativeTo: .largeTitle))
                .foregroundStyle(palette.ink)
            Text(summary)
                .font(.subheadline)
                .foregroundStyle(palette.ink3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var summary: String {
        if shelf == .books {
            let count = library.reading.filter { $0.isBook && $0.state == .ready }.count
            if count == 0, library.books.contains(where: { $0.state == .failed }) { return "A book couldn’t be imported." }
            return count == 0 ? "All books read" : count == 1 ? "1 book to read" : "\(count) books to read"
        }
        if shelf == .articles, library.articleItems.isEmpty { return "Add a link to read your first article." }
        return Self.summary(library.reading.filter(shelf.includes))
    }

    /// The line under the title. A link Spine couldn't open isn't a piece to
    /// read: its row says what went wrong. Nor is a preview read as far as
    /// it goes: once only those are left, everything has been read, as far
    /// as the previews go. The line says so, as they still stand under To
    /// read: “All read” alone sat over a list of two (LibraryJourney).
    static func summary(_ reading: [ArticleRecord]) -> String {
        let readable = reading.filter { $0.state != .failed && !$0.previewRead }
        let started = readable.filter(\.inProgress).count
        if readable.isEmpty {
            // Previews Spine has, not one it is finding again or couldn't.
            switch reading.filter({ $0.previewRead && $0.state == .ready }).count {
            case 0: break
            case 1: return "All read, as far as the preview goes. Share an article to Spine to add it."
            default: return "All read, as far as the previews go. Share an article to Spine to add it."
            }
            return reading.isEmpty ? "All read. Share an article to Spine to add it." : "Nothing to read yet."
        }
        let left = readable.count == 1 ? "1 piece to read" : "\(readable.count) pieces to read"
        return started > 0 ? "\(left) · \(started) under way" : left
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .kicker()
            .listRowInsets(EdgeInsets(top: 8, leading: 22, bottom: 2, trailing: 22))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private func row(_ record: ArticleRecord, selected: Bool) -> some View {
        if record.inboxBookID != nil {
            FailedBookRow(record: record)
                .listRowBackground(palette.bg)
        } else {
            readableRow(record, selected: selected)
        }
    }

    private func readableRow(_ record: ArticleRecord, selected: Bool) -> some View {
        Button { open(record.id) } label: {
            if record.isBook { BookRow(record: record, selected: selected) }
            else { ArticleRow(record: record, selected: selected) }
        }
            .buttonStyle(RowPress())
            .contextMenu { menu(record) }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) { library.remove(record.id) } label: { Label("Delete", systemImage: "trash") }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button { library.setFinished(record.id, !record.isFinished) } label: {
                    Label(record.isFinished ? "Not finished" : "Finished", systemImage: record.isFinished ? "arrow.uturn.backward" : "checkmark")
                }
                .tint(palette.solidAccent)
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 22, bottom: 0, trailing: 22))
            .listRowSeparatorTint(palette.line)
            .listRowBackground(palette.bg)
    }

    @ViewBuilder
    private func menu(_ record: ArticleRecord) -> some View {
        Button { open(record.id) } label: { Label("Read", systemImage: "book") }
        if !record.isBook {
            if record.state == .ready {
                // Through the reader, which has the notes, or gets them first.
                Button { onShare(record.id) } label: { Label("Share link", systemImage: "square.and.arrow.up") }
            } else {
                ShareLink(item: record.link.map(SpineLink.url) ?? record.url) { Label("Share link", systemImage: "square.and.arrow.up") }
            }
            Button { UIPasteboard.general.url = record.url } label: { Label("Copy the original link", systemImage: "link") }
        }
        Button { library.setFinished(record.id, !record.isFinished) } label: {
            Label(record.isFinished ? "Mark as not finished" : "Mark as finished", systemImage: record.isFinished ? "arrow.uturn.backward" : "checkmark")
        }
        if record.state == .failed {
            Button { library.find(record.id) } label: { Label("Try again", systemImage: "arrow.clockwise") }
        }
        Divider()
        Button(role: .destructive) { library.remove(record.id) } label: { Label("Delete", systemImage: "trash") }
    }

    private func open(_ id: String) {
        Haptics.tap("light")
        onSelect(id)
    }

    private func add(_ url: URL) {
        if shelf == .books { shelf = .all }
        let record = library.add(url: url)
        adding = false
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            open(record.id)
        }
    }

    /// The sample essay, back in the library and open.
    private func addSample() {
        guard let record = library.addSample() else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            open(record.id)
        }
    }
}

/// Pull-to-refresh on the library list whenever Library sync is paired.
private struct SyncPullToRefresh: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.refreshable {
                await LibrarySync.shared.refreshAndWait()
            }
        } else {
            content
        }
    }
}

/// The piece you're in the middle of, to pick up again.
private struct ContinueCard: View {
    let record: ArticleRecord
    var compactHeight = false
    var wide = false
    var selected = false
    @Environment(ReadingSpeedStore.self) private var speeds
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            if wide, let image = record.image {
                HStack(alignment: .center, spacing: 18) {
                    details
                    heroImage(image)
                        .frame(width: 164, height: 118)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(.trailing, 16)
                        .padding(.vertical, 16)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if let image = record.image {
                        heroImage(image)
                            .frame(height: compactHeight ? 104 : 150)
                            .frame(maxWidth: .infinity)
                            .clipped()
                    }
                    details
                }
            }
        }
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(selected ? palette.accent.opacity(0.65) : palette.line.opacity(0.7), lineWidth: selected ? 1.5 : 0.5)
        )
        .shadow(color: palette.softShadow, radius: 18, y: 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Continues where you left off")
    }

    private func heroImage(_ url: URL) -> some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.3))) { phase in
            if let picture = phase.image {
                picture.resizable().aspectRatio(contentMode: .fill)
            } else {
                palette.chip
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continue reading").kicker()
            Text(record.title)
                .font(.serif(24, weight: .semibold, relativeTo: .title2))
                .foregroundStyle(palette.ink)
                .lineLimit(usually: 3)
                .multilineTextAlignment(.leading)
            HStack(spacing: 10) {
                ProgressBar(value: record.progress)
                Text(record.minutesLeft(at: speeds.effectiveWPM(for: record.url)).map { "\($0) min left" } ?? "\(Int(record.progress * 100))%")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(palette.ink2)
                    .fixedSize()
            }
            HStack(spacing: 6) {
                Favicon(url: record.favicon, site: record.site, size: 15)
                Text(record.source)
                    .font(.footnote)
                    .foregroundStyle(palette.ink3)
                    .lineLimit(usually: 1)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row that darkens a touch under the finger.
private struct RowPress: ButtonStyle {
    @Environment(\.palette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.chip)
                    .padding(.horizontal, -12)
                    .opacity(configuration.isPressed ? 1 : 0)
            }
            .animation(.easeOut(duration: configuration.isPressed ? 0.05 : 0.25), value: configuration.isPressed)
    }
}

/// A card that gives a little under the finger.
private struct CardPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.spring(duration: 0.3, bounce: 0.3), value: configuration.isPressed)
    }
}

struct ProgressBar: View {
    let value: Double
    var height: CGFloat = 4
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(palette.chip2)
                .overlay(alignment: .leading) {
                    Capsule().fill(palette.accent).frame(width: max(4, proxy.size.width * min(1, value)))
                }
        }
        .frame(height: height)
    }
}

/// A site's icon on a small white tile, or its first letter, so every row's
/// icon is the same size and shape.
struct Favicon: View {
    let url: URL?
    let site: String
    var size: CGFloat = 16
    @Environment(\.palette) private var palette

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(Color.white)
            .overlay {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                            .padding(size * 0.1)
                    } else {
                        Text(String(site.prefix(1)).uppercased())
                            .font(.system(size: size * 0.6, weight: .bold))
                            .foregroundStyle(Color(hex: 0x5e5d59))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
