import ImageIO
import SwiftUI

/// How the library shows its pieces: rows to scan, or covers to browse.
enum LibraryLayout: String {
    case list, gallery

    /// Where the choice is kept. Debug builds apply their launch options here,
    /// once and before the library first reads it:
    ///
    ///   -SpineReset YES                back to the list
    ///   -SpineLibraryLayout gallery    start in the gallery
    static let store: UserDefaults = {
        let store = AppGroup.defaults
        #if DEBUG
        let options = UserDefaults.standard
        if options.bool(forKey: "SpineReset") { store.removeObject(forKey: key) }
        if let layout = options.string(forKey: "SpineLibraryLayout").flatMap(LibraryLayout.init(rawValue:)) {
            store.set(layout.rawValue, forKey: key)
        }
        #endif
        return store
    }()

    static let key = "libraryLayout"

    var other: LibraryLayout { self == .list ? .gallery : .list }
    var symbol: String { self == .list ? "list.bullet" : "square.grid.2x2" }
    var label: String { self == .list ? "List view" : "Gallery view" }
}

/// The gallery's measurements. A card is as tall as a book's cover, so books
/// and articles share one grid.
enum GalleryLayout {
    static let margin: CGFloat = 16
    static let rowSpacing: CGFloat = 22
    /// A cover's width over its height, as BookCover draws it.
    static let cover: CGFloat = 1 / 1.48

    /// Two columns on a phone, as many as fit on a wide canvas, and one at the
    /// accessibility text sizes, where half a screen holds only a word or two.
    static func columns(width: CGFloat, accessibilitySize: Bool) -> [GridItem] {
        if accessibilitySize { return [GridItem(.flexible(), alignment: .topLeading)] }
        if width >= 560 {
            // Three at least: 168 points fit only two just past 560, with a gap beside them.
            let third = (width - 2 * margin - 2 * 18) / 3
            return [GridItem(.adaptive(minimum: min(168, third), maximum: 220), spacing: 18, alignment: .top)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 2)
    }
}

/// The unfinished pieces of a shelf, those under way first. Both parts keep
/// the library's order.
struct GallerySections {
    let active: [ArticleRecord]
    let waiting: [ArticleRecord]

    init(_ reading: [ArticleRecord]) {
        func underWay(_ record: ArticleRecord) -> Bool { record.inProgress && record.state == .ready }
        active = reading.filter(underWay)
        waiting = reading.filter { !underWay($0) }
    }

    /// The list's words for what's waiting.
    func waitingTitle(books: Bool) -> String {
        books ? "Unread" : active.isEmpty ? "To read" : "Up next"
    }
}

/// The few words a card has room for.
enum GalleryText {
    /// Under a cover: the place in a book under way, or else who wrote it.
    static func book(_ record: ArticleRecord, wpm: Double = ReadingSpeed.defaultWPM) -> String {
        if record.inProgress {
            return "Ch. \((record.currentChapterIndex ?? 0) + 1) · \(Int((record.progress * 100).rounded()))%"
        }
        return record.byline ?? record.bookProgressLabel(at: wpm) ?? "Book"
    }

    /// A headline with no picture fills its card: the shorter it is, the
    /// larger it's set, as long as its longest word fits on a line. The
    /// narrowest card, in an iPad's sidebar, has room for 119 points; larger
    /// text leaves less.
    static func posterSize(_ title: String, textScale: CGFloat = 1) -> CGFloat {
        let words = title.split { $0 == " " || $0 == "-" }.map { String($0) as NSString }
        func fits(_ size: CGFloat) -> Bool {
            let font = Newsreader.uiFont(size, weight: .semibold)
            return words.allSatisfy { $0.size(withAttributes: [.font: font]).width * textScale <= 119 }
        }
        let largest: CGFloat = title.count <= 24 ? 24 : title.count <= 48 ? 21 : 18
        return [24, 21, 18].first { $0 <= largest && fits($0) } ?? 15
    }

    /// Why an article didn't open, in a few words. VoiceOver reads the whole reason.
    static func failure(_ record: ArticleRecord) -> String {
        switch record.failureKind {
        case .signIn: "Sign in to read"
        case .noArticle: "No article found"
        case .temporary: "Couldn’t load"
        case .unreadable, nil: "Couldn’t open"
        }
    }
}

// MARK: Books

/// A book as it stands on a shelf: its cover, then its title and author.
struct BookGalleryCard: View {
    let record: ArticleRecord
    var selected = false
    @Environment(ReadingSpeedStore.self) private var speeds
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.clear
                .aspectRatio(GalleryLayout.cover, contentMode: .fit)
                .overlay { GeometryReader { BookCover(record: record, width: $0.size.width) } }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(palette.accent, lineWidth: 1.5)
                            .padding(-5)
                    }
                }
                .frame(maxWidth: type.isAccessibilitySize ? 200 : .infinity)
            if record.inProgress { ProgressBar(value: record.progress, height: 3) }
            VStack(alignment: .leading, spacing: 3) {
                Text(record.title)
                    .font(.serif(16, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(record.isFinished ? palette.ink2 : palette.ink)
                    .lineLimit(usually: 2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Text(GalleryText.book(record, wpm: speeds.effectiveWPM(for: record.url)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.ink3)
                        .lineLimit(usually: 1)
                    map
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var map: some View {
        switch BookMapRunner.shared.state(for: record.id) {
        case .digesting, .synthesizing:
            ProgressView().controlSize(.mini).accessibilityLabel("Mapping")
        default:
            if record.hasBookMap == true {
                Image(systemName: "sparkle")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityLabel("Mapped")
            }
        }
    }
}

/// A shared book that couldn't be imported, in the place its cover would have.
struct FailedBookGalleryCard: View {
    let record: ArticleRecord
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette

    var body: some View {
        GalleryCard(fill: palette.surface) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(palette.ink3)
                    .accessibilityHidden(true)
                Text(record.title)
                    .font(.serif(16, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(palette.ink2)
                    .lineLimit(usually: 3)
                Text(record.failure ?? "Couldn’t import this book.")
                    .font(.caption)
                    .foregroundStyle(palette.ink3)
                    .lineLimit(usually: 3)
                Spacer(minLength: 0)
                if library.working.contains(record.id) {
                    ProgressView().controlSize(.small)
                        .frame(minHeight: 44)
                        .accessibilityLabel("Importing book")
                } else {
                    AdaptiveStack(spacing: 0) {
                        Button { library.retrySharedBook(record) } label: { action("Retry", palette.accent) }
                        Button(role: .destructive) { library.remove(record.id) } label: { action("Remove", palette.ink2) }
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, -10)
                }
            }
        }
    }

    private func action(_ title: String, _ color: Color) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }
}

// MARK: Articles

/// An article as a magazine card: its picture and headline, or the headline
/// alone, set larger, when it has no picture.
struct ArticleGalleryCard: View {
    let record: ArticleRecord
    var selected = false
    @Environment(ReadingSpeedStore.self) private var speeds
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .headline) private var textScale: CGFloat = 1
    @State private var pictureFailed = false

    /// One column, at the accessibility sizes, has room for any word.
    private var headline: CGFloat {
        picture == nil ? GalleryText.posterSize(record.title, textScale: type.isAccessibilitySize ? 1 : textScale) : 16
    }

    private var wpm: Double { speeds.effectiveWPM(for: record.url) }
    private var picture: URL? { pictureFailed ? nil : record.image }

    var body: some View {
        GalleryCard(fill: picture == nil ? palette.surface : palette.raised, selected: selected) {
            VStack(alignment: .leading, spacing: 8) {
                if ArticleRow.namesSite(record) { source }
                if picture == nil {
                    Capsule().fill(palette.accent).frame(width: 22, height: 1.5)
                        .padding(.top, 6).padding(.bottom, 2)
                        .accessibilityHidden(true)
                }
                Text(record.title)
                    .font(.serif(headline, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(record.isFinished || record.state == .failed ? palette.ink2 : palette.ink)
                    .lineLimit(usually: picture == nil ? 4 : 3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                footer
            }
        } top: {
            if let picture { hero(picture) }
        }
        .contentShape(RoundedRectangle(cornerRadius: GalleryCardShape.radius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .onChange(of: record.image) { pictureFailed = false }
    }

    private func hero(_ url: URL) -> some View {
        Color.clear
            .aspectRatio(1.65, contentMode: .fit)
            .frame(maxWidth: .infinity, minHeight: 108)
            .overlay {
                // No picture after all: a headline card, not a grey box.
                CardPicture(url: url) { pictureFailed = true }.id(url)
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private var source: some View {
        HStack(spacing: 6) {
            Favicon(url: record.favicon, site: record.site, size: 14)
            Text(record.source).kicker().lineLimit(usually: 1).minimumScaleFactor(0.85)
            if record.openedAt == nil, record.state == .ready {
                Circle().fill(palette.accent).frame(width: 6, height: 6)
                    .accessibilityLabel("New")
            }
        }
    }

    @ViewBuilder private var footer: some View {
        Group {
            switch record.state {
            case .finding:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(palette.ink3)
                    Text("Finding…")
                }
            case .failed:
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                    Text(GalleryText.failure(record))
                        .accessibilityLabel(record.failure ?? GalleryText.failure(record))
                }
                .foregroundStyle(palette.ink2)
            case .ready:
                VStack(alignment: .leading, spacing: 8) {
                    AdaptiveStack(spacing: 5) {
                        if let time = record.readingTime(at: wpm) { Text(time) }
                        if record.isPreview {
                            Text("·").foregroundStyle(palette.ink4).separatorInLine()
                            Text("Preview")
                        } else if let supercut = record.supercutMinutes(at: wpm) {
                            Text("·").foregroundStyle(palette.ink4).separatorInLine()
                            HStack(spacing: 2) {
                                Image(systemName: "sparkle").font(.caption2.weight(.bold)).imageScale(.small)
                                Text("\(supercut)m")
                            }
                            .foregroundStyle(palette.accent)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(supercut) min supercut")
                        }
                    }
                    if ArticleRow.showsBar(record) { ProgressBar(value: record.progress, height: 3) }
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(palette.ink3)
        .lineLimit(usually: 1)
    }
}

/// An article's picture, kept no larger than a card shows it. It starts again
/// each time its card comes on screen: once scrolling had cancelled an
/// AsyncImage it stayed grey for good, as every card flown past did.
struct CardPicture: View {
    let url: URL
    let onFailure: () -> Void
    @Environment(\.palette) private var palette
    @State private var image: UIImage?

    var body: some View {
        palette.chip
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                }
            }
            .task {
                guard image == nil else { return }
                let data = try? await URLSession.shared.data(from: url).0
                var picture: UIImage?
                if let data { picture = await Self.picture(data) }
                guard !Task.isCancelled else { return }
                if let picture {
                    withAnimation(.easeOut(duration: 0.3)) { image = picture }
                } else {
                    onFailure()
                }
            }
    }

    /// Nil for anything that isn't a picture, such as a site's error page.
    @concurrent nonisolated static func picture(_ data: Data) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

// MARK: The card

enum GalleryCardShape {
    static let radius: CGFloat = 18
}

/// The paper a card is printed on: never shorter than a cover of its width,
/// nor than a picture with three lines of headline under it, so the cards in a
/// row end together.
private struct GalleryCard<Top: View, Content: View>: View {
    let fill: Color
    var selected = false
    @ViewBuilder let content: Content
    @ViewBuilder let top: Top
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type
    /// The words' share of the shortest card, which grows with the text size.
    @ScaledMetric(relativeTo: .headline) private var words: CGFloat = 112

    init(fill: Color, selected: Bool = false, @ViewBuilder content: () -> Content, @ViewBuilder top: () -> Top = { EmptyView() }) {
        self.fill = fill
        self.selected = selected
        self.content = content()
        self.top = top()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: GalleryCardShape.radius, style: .continuous)
        CardHeight(ratio: type.isAccessibilitySize ? 0 : GalleryLayout.cover, least: type.isAccessibilitySize ? 0 : 140 + words) {
            VStack(spacing: 0) {
                top.layoutPriority(1)
                content
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background(fill, in: shape)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(selected ? palette.accent : palette.line.opacity(0.7), lineWidth: selected ? 1.5 : 0.5)
        }
        .shadow(color: palette.softShadow, radius: 10, y: 4)
    }
}

/// Gives its one view the column's width and the height of a cover that wide,
/// or more when the view needs it.
private nonisolated struct CardHeight: Layout {
    /// Width over height, or 0 for the view's own height.
    let ratio: CGFloat
    let least: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let own = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        return CGSize(width: width, height: max(own, least, ratio > 0 ? width / ratio : 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
