import SwiftUI
import Observation

nonisolated enum Lens: String, CaseIterable, Identifiable, Codable {
    case read, skim, supercut, outline

    var id: String { rawValue }

    var label: String {
        switch self {
        case .read: "Read"
        case .skim: "Skim"
        case .supercut: "Supercut"
        case .outline: "Outline"
        }
    }

    var about: String {
        switch self {
        case .read: "Everything, as written"
        case .skim: "Scroll quickly, and the key sentences stay while the rest fades"
        case .supercut: "Only the key sentences; the rest folds into pills"
        case .outline: "Each section folds under a short note"
        }
    }
}

enum ReaderFont: String, CaseIterable, Identifiable, Codable {
    case newsreader, charter, sans

    var id: String { rawValue }
    var label: String {
        switch self {
        case .newsreader: "Newsreader"
        case .charter: "Charter"
        case .sans: "Sans"
        }
    }

    /// The font's name in the font itself, at 16 points, growing with the
    /// phone's text size.
    var preview: Font {
        switch self {
        case .newsreader: .serif(16, relativeTo: .callout)
        case .charter: .custom("Charter-Roman", size: 16, relativeTo: .callout)
        case .sans: .callout
        }
    }
}

enum ReaderWidth: String, CaseIterable, Identifiable, Codable {
    case narrow, medium, wide
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum Leading: String, CaseIterable, Identifiable, Codable {
    case compact, normal, airy
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// How the reader likes to read, kept in the app group so the share extension
/// sees the same theme.
@Observable
final class ReaderSettings {
    static let shared = ReaderSettings()

    /// The reader's text sizes: 14 to 30 at iOS's usual text size, the top
    /// growing with the phone's text size, as the default does, so Larger
    /// text always has room.
    static var sizes: ClosedRange<Int> { sizes(for: nil) }

    /// The text sizes for a text size other than the phone's, for tests.
    static func sizes(for traits: UITraitCollection?) -> ClosedRange<Int> {
        14...max(30, scaled(30, traits))
    }

    /// The size a new reader starts at: 19 at iOS's usual text size, growing
    /// with the phone's, as its body text does.
    static func defaultSize(for traits: UITraitCollection? = nil) -> Int {
        scaled(19, traits)
    }

    private static func scaled(_ size: CGFloat, _ traits: UITraitCollection?) -> Int {
        let body = UIFontMetrics(forTextStyle: .body)
        let value = traits.map { body.scaledValue(for: size, compatibleWith: $0) } ?? body.scaledValue(for: size)
        return Int(value.rounded())
    }

    var theme: ThemeChoice { didSet { save("theme", theme.rawValue) } }
    var font: ReaderFont { didSet { save("font", font.rawValue) } }
    var size: Int { didSet { save("size", size) } }
    var width: ReaderWidth { didSet { save("width", width.rawValue) } }
    var leading: Leading { didSet { save("leading", leading.rawValue) } }
    var lens: Lens { didSet { save("lens", lens.rawValue) } }
    /// Preferred unfolded reading surface on iPhone Duo: two-page book spread or continuous scroll.
    var duoLayout: DuoReadingMode { didSet { save("duoLayout", duoLayout.rawValue) } }
    /// The same choice on every narrower screen, where a book is one page at a time.
    var compactLayout: DuoReadingMode { didSet { save("compactLayout", compactLayout.rawValue) } }
    /// Key sentences turn the accent colour while you skim.
    var emphasis: Bool { didSet { save("emphasis", emphasis) } }
    /// A line in the author's voice inside each pill.
    var bridges: Bool { didSet { save("bridges", bridges) } }
    /// Other ways to group lists.
    var regroup: Bool { didSet { save("regroup", regroup) } }
    /// Chunky lists as cards you slide through.
    var cards: Bool { didSet { save("cards", cards) } }
    /// Ask ChatGPT for notes as soon as an article opens.
    var autoRead: Bool { didSet { save("autoRead", autoRead) } }
    /// Articles shorter than this aren't read unless you ask.
    var minWords: Int { didSet { save("minWords", minWords) } }
    /// Time pieces at the reader's own pace, learned as they read.
    var learnReadingSpeed: Bool { didSet { save("learnReadingSpeed", learnReadingSpeed) } }
    /// Who the pages you share say they're from: nil until Spine has asked,
    /// empty for nobody.
    var shareName: String? { didSet { store.set(shareName, forKey: "shareName") } }

    private let store = AppGroup.defaults

    private init() {
        let store = AppGroup.defaults
        func string<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            store.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
        }
        func flag(_ key: String, _ fallback: Bool) -> Bool {
            store.object(forKey: key) as? Bool ?? fallback
        }
        theme = string("theme", ThemeChoice.auto)
        font = string("font", ReaderFont.newsreader)
        let sizes = Self.sizes
        size = min(max(store.object(forKey: "size") as? Int ?? Self.defaultSize(), sizes.lowerBound), sizes.upperBound)
        width = string("width", ReaderWidth.medium)
        leading = string("leading", Leading.normal)
        lens = string("lens", Lens.skim)
        duoLayout = string("duoLayout", DuoReadingMode.book)
        compactLayout = string("compactLayout", DuoReadingMode.scroll)
        emphasis = flag("emphasis", true)
        bridges = flag("bridges", true)
        regroup = flag("regroup", true)
        cards = flag("cards", false)
        autoRead = flag("autoRead", true)
        minWords = store.object(forKey: "minWords") as? Int ?? 500
        learnReadingSpeed = flag("learnReadingSpeed", true)
        shareName = store.string(forKey: "shareName")
    }

    private func save(_ key: String, _ value: Any) {
        store.set(value, forKey: key)
    }

    /// Back to a new install's settings, with nothing saved, so the size
    /// follows the phone's text size again. For tests that start from nothing.
    func reset() {
        theme = .auto
        font = .newsreader
        size = Self.defaultSize()
        width = .medium
        leading = .normal
        lens = .skim
        duoLayout = .book
        compactLayout = .scroll
        emphasis = true
        bridges = true
        regroup = true
        cards = false
        autoRead = true
        minWords = 500
        learnReadingSpeed = true
        shareName = nil
        for key in ["theme", "font", "size", "width", "leading", "lens", "duoLayout", "compactLayout", "emphasis", "bridges", "regroup", "cards", "autoRead", "minWords", "learnReadingSpeed"] {
            store.removeObject(forKey: key)
        }
    }

    func palette(_ scheme: ColorScheme) -> Palette { theme.resolved(scheme).palette }

    /// What the reader in the web view needs to lay out the page.
    func web(_ scheme: ColorScheme) -> [String: Any] {
        [
            "theme": theme.resolved(scheme).rawValue,
            "font": font.rawValue,
            "size": size,
            "width": width.rawValue,
            "leading": leading.rawValue,
            "lens": lens.rawValue,
            "emphasis": emphasis,
            "bridges": bridges,
            "regroup": regroup,
            "cards": cards,
            "autoRead": autoRead,
            "minWords": minWords,
        ]
    }

    func appearance(_ scheme: ColorScheme) -> [String: Any] {
        [
            "theme": theme.resolved(scheme).rawValue,
            "font": font.rawValue,
            "size": size,
            "width": width.rawValue,
            "leading": leading.rawValue,
        ]
    }

    var ideas: [String: Any] {
        ["emphasis": emphasis, "bridges": bridges, "regroup": regroup, "cards": cards]
    }

    /// Something that changes whenever the page's look does, to watch.
    func appearanceKey(_ scheme: ColorScheme) -> String {
        "\(theme.resolved(scheme).rawValue)|\(font.rawValue)|\(size)|\(width.rawValue)|\(leading.rawValue)"
    }

    var ideasKey: String { "\(emphasis)|\(bridges)|\(regroup)|\(cards)" }
}
