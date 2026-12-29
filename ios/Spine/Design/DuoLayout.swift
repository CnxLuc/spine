import SwiftUI
import UIKit

/// Device-appropriate nouns so iPad screens say "this iPad" and "Landscape layout"
/// while iPhone and iPhone Duo keep their exact existing strings.
enum DeviceCopy {
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    static var modelName: String { isPad ? "iPad" : "iPhone" }
    static var noun: String { isPad ? "iPad" : "phone" }
    static var appName: String { isPad ? "Spine for iPad" : "Spine for iPhone" }
    static var wideLayoutTitle: String { isPad ? "Landscape layout" : "Unfolded layout" }
}

/// Which physical surface Spine is currently drawn on, derived strictly from
/// view-local geometry and size classes (never `userInterfaceIdiom`, since
/// iPhone Duo is always `.phone`).
enum DuoCanvas: String, CaseIterable, Equatable, Sendable {
    case compact = "compact"
    case outer = "outer"
    case innerPortrait = "inner-portrait"
    case innerBook = "inner-book"
    case splitPane = "split-pane"
}

/// How the reader lays out an article: in pages that turn, or in one column that scrolls.
enum DuoReadingMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case book
    case scroll

    var id: String { rawValue }

    var label: String {
        switch self {
        case .book: "Book"
        case .scroll: "Scroll"
        }
    }

    var symbol: String {
        switch self {
        case .book: "book.pages"
        case .scroll: "scroll"
        }
    }

    var about: String {
        switch self {
        case .book: "Two facing pages across the fold"
        case .scroll: "One continuous column"
        }
    }

    /// The `mode` value `window.spine.command("layout", ...)` takes on the book canvas.
    var webMode: String {
        switch self {
        case .book: "spread"
        case .scroll: "scroll"
        }
    }
}

/// The layout description passed from Swift to `ios/web/reader.js` via `layout`.
struct ReaderWebLayout: Equatable, Sendable {
    /// The `mode` for one page at a time, on every canvas narrower than a book.
    static let onePage = "paged"

    let top: CGFloat
    let bottom: CGFloat
    let left: CGFloat
    let right: CGFloat
    let mode: String
    let hingeX: CGFloat
    let hingeGap: CGFloat
    let canvas: DuoCanvas

    /// Pages turn instead of the web view scrolling.
    var turnsPages: Bool { mode != DuoReadingMode.scroll.webMode }

    var payload: [String: Any] {
        [
            "top": top,
            "bottom": bottom,
            "left": left,
            "right": right,
            "mode": mode,
            "hingeX": hingeX,
            "hingeGap": hingeGap,
            "canvas": canvas.rawValue,
        ]
    }
}

/// Pure, view-local geometry for iPhone, iPhone Duo, and iPad. Computed solely
/// from container dimensions, view-local safe areas, and trait size classes so
/// every fold, unfold, rotation, Split View, Slide Over, and Stage Manager
/// resize behaves deterministically.
struct DuoGeometry: Equatable {
    let size: CGSize
    let safeArea: EdgeInsets
    let horizontalSizeClass: UserInterfaceSizeClass?
    let verticalSizeClass: UserInterfaceSizeClass?
    /// Where iOS says the fold runs down the screen, in the same full-frame
    /// coordinates as `size`. Nil on iPad, and wherever the fold runs across.
    var foldX: CGFloat? = nil

    /// True when iOS moves navigation/status chrome into a side-anchored lateral
    /// rail (~84 pt) along the leading or trailing edge (Duo outer & Split View).
    var isLateralChrome: Bool {
        safeArea.trailing > 40 || safeArea.leading > 40
    }

    /// True on shorter viewports like the 5.4" outer screen (678 pt), outer
    /// landscape (466 pt), and the 7.6" unfolded book landscape (669 pt).
    var isCompactHeight: Bool {
        size.height > 0 && size.height < 720
    }

    /// True on the unfolded 7.6" inner display in either orientation (669×951 or 951×669).
    /// Excludes slab iPhones rotated to landscape (`.regular × .compact`).
    var isWideCanvas: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular && size.width >= 600
    }

    /// True on the unfolded landscape book canvas (951×669, or 890×626 Display Zoom)
    /// where the physical hinge runs vertically down the center.
    var isBookCanvas: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular && size.width >= 780 && size.width > size.height
    }

    /// The x-coordinate of the vertical spine fold on the unfolded book canvas, from
    /// the frame's leading edge. The safe area never moves it: iOS stands the reader's
    /// bars along one side of the inner screen, so the insets are rarely even.
    var hingeX: CGFloat {
        isBookCanvas ? foldX ?? size.width / 2 : 0
    }

    /// The center gutter reserved between facing pages in Book Spread mode:
    /// 60 pt across the ~40 pt physical fold on iPhone Duo, scaling up on wider
    /// iPad canvases so each facing page keeps a calm book measure with generous,
    /// symmetric outer and inner margins (`pad == gap / 2`).
    var hingeGap: CGFloat {
        guard isBookCanvas else { return 0 }
        guard size.width >= 1020 else { return 60 }
        let half = size.width / 2
        let targetColumn = min(532, 420 + (half - 475.5) * 0.52)
        let raw = max(60, Int((half - targetColumn).rounded()))
        return CGFloat(raw.isMultiple(of: 2) ? raw : raw + 1)
    }

    var canvas: DuoCanvas {
        if isBookCanvas { return .innerBook }
        if isWideCanvas { return .innerPortrait }
        if isLateralChrome {
            if size.height > 0, size.height < 720 {
                if verticalSizeClass == .compact || size.width > size.height {
                    return .outer
                }
                // Full-frame Duo outer portrait is 466×678 (~436 pt in Display Zoom) with a trailing rail;
                // inner Split View panes are either narrower content widths (< 420 pt),
                // left-rail panes (leading > 40), or ~475×669 half-inner frames.
                if safeArea.trailing > 40, safeArea.leading <= 40, size.width >= 420, size.width <= 470 {
                    return .outer
                }
            }
            return .splitPane
        }
        if isCompactHeight { return .outer }
        return .compact
    }

    /// Resolves whether the reader turns pages or scrolls. Two facing pages need the full
    /// unfolded book canvas with no sidebar or companion pane; every narrower canvas
    /// follows `compact`, where a book shows one page at a time.
    func effectiveReadingMode(
        preferred: DuoReadingMode,
        compact: DuoReadingMode = .scroll,
        hasCompanionPanel: Bool = false,
        sidebarVisible: Bool = false
    ) -> DuoReadingMode {
        guard isBookCanvas else { return compact }
        guard !hasCompanionPanel, !sidebarVisible else { return .scroll }
        return preferred
    }

    /// Width of the left Companion Split pane, which starts at the leading safe area:
    /// up to the physical fold on iPhone Duo, and a poised editorial sidebar on wider iPads.
    var companionWidth: CGFloat {
        if foldX == nil, size.width >= 1020 { return min(420, floor(size.width * 0.34)) }
        return max(0, hingeX - safeArea.leading)
    }

    /// Available width on each side of the center gutter for bottom chrome, on the
    /// side the bars leave narrower.
    private var halfChromeClearance: CGFloat {
        let narrower = min(hingeX - safeArea.leading, size.width - safeArea.trailing - hingeX)
        return floor(narrower - hingeGap / 2) - 22
    }

    /// Max width for the right-thumb `LensBar` so it stays cleanly clear of the center gutter.
    var paneMaxChromeWidth: CGFloat {
        isBookCanvas ? max(240, min(400, halfChromeClearance)) : 420
    }

    /// Max width for the left-thumb Spine Utility Pill on the book canvas.
    var utilityPillMaxWidth: CGFloat {
        isBookCanvas ? max(200, min(340, halfChromeClearance)) : 0
    }

    /// Max width for `ReaderStatus` so status cards never straddle the center spine.
    var statusCardMaxWidth: CGFloat {
        isBookCanvas ? max(260, min(410, halfChromeClearance)) : 440
    }

    /// Compact `LensBar` segment height on short viewports (outer 678 pt, book 669 pt).
    var lensBarHeight: CGFloat {
        isCompactHeight ? 40 : 46
    }

    // MARK: Bottom chrome

    /// How far the lens dock and the utility pill sit from the sides of the book
    /// canvas, and from the foot of every screen with a home indicator. The same
    /// both ways, so the round chat button nests in the screen's rounded corner.
    static let chromeCornerInset: CGFloat = 18

    /// The top of the home indicator, up from the edge of the screen: a 5 pt bar, 8 pt up.
    static let homeIndicatorTop: CGFloat = 13

    /// The lens dock's height: the bar's segments and its 4 pt rim. The chat
    /// button beside it is a circle of this diameter.
    var chromeHeight: CGFloat { lensBarHeight + 8 }

    /// How far the chrome's foot sits from the physical bottom edge. It is measured
    /// from the edge, not from the safe area: on top of the safe area it floated
    /// 28 pt up on iPhone Duo, beside an 18 pt side margin.
    func chromeBottomFromEdge(safeBottom: CGFloat) -> CGFloat {
        // A square-cornered screen with a home button.
        if safeBottom <= 0 { return 12 }
        // No home indicator takes more than 34 pt: this is the keyboard, and the chrome rides over it.
        if safeBottom > 40 { return safeBottom + 8 }
        // Upright iPhones reserve 34 pt, and there the dock lies right over the indicator: 21 pt.
        return max(Self.chromeCornerInset, safeBottom - Self.homeIndicatorTop)
    }

    /// The same distance as padding inside the safe area. Negative where the chrome reaches into it.
    var chromeBottomPadding: CGFloat {
        chromeBottomFromEdge(safeBottom: safeArea.bottom) - safeArea.bottom
    }

    /// The room the page leaves at its foot: the chrome, and a little air over it.
    func pageBottomInset(safeBottom: CGFloat) -> CGFloat {
        chromeBottomFromEdge(safeBottom: safeBottom) + chromeHeight + (isCompactHeight ? 10 : 12)
    }

    /// The height of the fade behind the chrome, from the physical bottom edge. It starts
    /// well over the chrome, so a line of text has mostly gone by the time it gets there.
    var bottomShadeHeight: CGFloat {
        chromeBottomFromEdge(safeBottom: safeArea.bottom) + chromeHeight + (isCompactHeight ? 48 : 56)
    }

    func webLayout(insets: EdgeInsets, mode: DuoReadingMode) -> ReaderWebLayout {
        let isSpread = isBookCanvas && mode == .book
        return ReaderWebLayout(
            top: insets.top,
            bottom: insets.bottom,
            left: insets.leading,
            right: insets.trailing,
            mode: isSpread || mode == .scroll ? mode.webMode : ReaderWebLayout.onePage,
            hingeX: isSpread ? hingeX : 0,
            hingeGap: isSpread ? hingeGap : 0,
            canvas: canvas
        )
    }

    /// Builds `DuoGeometry` from a SwiftUI `GeometryProxy`, reconstructing the full
    /// view-local frame (`size + safeAreaInsets`) so hiding the navigation bar never
    /// perturbs height or canvas classification.
    static func from(
        proxy: GeometryProxy,
        horizontalSizeClass: UserInterfaceSizeClass?,
        verticalSizeClass: UserInterfaceSizeClass?
    ) -> DuoGeometry {
        let safe = proxy.safeAreaInsets
        let full = CGSize(
            width: proxy.size.width + safe.leading + safe.trailing,
            height: proxy.size.height + safe.top + safe.bottom
        )
        return DuoGeometry(
            size: full,
            safeArea: safe,
            horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass,
            foldX: proxy.verticalFoldX
        )
    }
}

extension GeometryProxy {
    /// Where the fold of iPhone Duo runs down this view, from the leading edge of its
    /// full frame, safe area included. The fold counts as inactive while the phone lies
    /// fully open, which is how people read, so inactive ones are asked for too.
    nonisolated var verticalFoldX: CGFloat? {
        // Xcode 26, which some CI jobs use, doesn't know of reserved regions.
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            return reservedRegions(kind: .division, options: .includeInactive)
                .first { $0.frame.height > $0.frame.width }
                .map { $0.frame.midX + safeAreaInsets.leading }
        }
        #endif
        return nil
    }
}

/// A whisper-quiet bookbinding crease centered on the vertical fold of iPhone Duo:
/// a soft feather of paper shadow in light themes, and a delicate hairline with faint
/// depth in dark themes. Purely atmospheric; never intercepts touches or VoiceOver.
///
/// It takes no width, so its hairline falls exactly where it's put, whatever the
/// width of the shadow around it.
struct SpineCreaseOverlay: View {
    /// Draws a crisp center hairline to ground the seam between companion pane and prose.
    var showDivider = false
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            if palette.isDark {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: Color.black.opacity(palette.bgHex == 0x000000 ? 0 : 0.22), location: 0.5),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 24)
                Rectangle()
                    .fill(palette.line.opacity(showDivider ? 0.85 : 0.5))
                    .frame(width: 0.5)
            } else {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: palette.ink.opacity(0.016), location: 0.34),
                        .init(color: palette.ink.opacity(0.05), location: 0.48),
                        .init(color: palette.ink.opacity(0.085), location: 0.50),
                        .init(color: palette.ink.opacity(0.05), location: 0.52),
                        .init(color: palette.ink.opacity(0.016), location: 0.66),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 28)
                Rectangle()
                    .fill(palette.line.opacity(showDivider ? 0.55 : 0.22))
                    .frame(width: 0.5)
            }
        }
        .ignoresSafeArea(edges: .vertical)
        .frame(width: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Lays the crease over the fold, in a view that fills the reader's safe area.
    func onHinge(of geometry: DuoGeometry) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: geometry.hingeX - geometry.safeArea.leading)
    }
}
