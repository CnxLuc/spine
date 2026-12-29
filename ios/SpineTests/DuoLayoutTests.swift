import SwiftUI
import XCTest
@testable import Spine

/// Geometry, layout mode, hinge clearance, spread folio formatting, and settings
/// persistence across every iPhone and iPhone Duo viewport.
@MainActor
final class DuoLayoutTests: XCTestCase {
    func testStandardIPhoneGeometry() {
        let geometry = DuoGeometry(
            size: CGSize(width: 402, height: 874),
            safeArea: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        XCTAssertEqual(geometry.canvas, .compact)
        XCTAssertFalse(geometry.isLateralChrome)
        XCTAssertFalse(geometry.isCompactHeight)
        XCTAssertFalse(geometry.isWideCanvas)
        XCTAssertFalse(geometry.isBookCanvas)
        XCTAssertEqual(geometry.hingeX, 0)
        XCTAssertEqual(geometry.hingeGap, 0)
        XCTAssertEqual(geometry.lensBarHeight, 46)
        XCTAssertEqual(geometry.effectiveReadingMode(preferred: .book), .scroll)
    }

    func testOuterPortraitAndDisplayZoomWithLateralRail() {
        for size in [CGSize(width: 466, height: 678), CGSize(width: 436, height: 634)] {
            let geometry = DuoGeometry(
                size: size,
                safeArea: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 84),
                horizontalSizeClass: .compact,
                verticalSizeClass: .regular
            )
            XCTAssertEqual(geometry.canvas, .outer, "Expected outer canvas for \(size)")
            XCTAssertTrue(geometry.isLateralChrome)
            XCTAssertTrue(geometry.isCompactHeight)
            XCTAssertFalse(geometry.isWideCanvas)
            XCTAssertFalse(geometry.isBookCanvas)
            XCTAssertEqual(geometry.hingeX, 0)
            XCTAssertEqual(geometry.hingeGap, 0)
            XCTAssertEqual(geometry.lensBarHeight, 40)
            XCTAssertEqual(geometry.effectiveReadingMode(preferred: .book), .scroll)
        }

        let geometry = DuoGeometry(
            size: CGSize(width: 466, height: 678),
            safeArea: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 84),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        let web = geometry.webLayout(insets: EdgeInsets(top: 12, leading: 0, bottom: 86, trailing: 84), mode: .scroll)
        XCTAssertEqual(web.mode, "scroll")
        XCTAssertEqual(web.canvas, .outer)
        XCTAssertEqual(web.top, 12)
        XCTAssertEqual(web.right, 84)
        XCTAssertEqual(web.hingeX, 0)
        XCTAssertEqual(web.hingeGap, 0)
    }

    func testSlabIPhoneLandscapeNeverMisclassifiesAsBookCanvas() {
        let slabLandscape = DuoGeometry(
            size: CGSize(width: 956, height: 440),
            safeArea: EdgeInsets(top: 0, leading: 59, bottom: 21, trailing: 59),
            horizontalSizeClass: .regular,
            verticalSizeClass: .compact
        )
        XCTAssertFalse(slabLandscape.isBookCanvas)
        XCTAssertFalse(slabLandscape.isWideCanvas)
        XCTAssertTrue(slabLandscape.isCompactHeight)
        XCTAssertEqual(slabLandscape.hingeX, 0)
        XCTAssertEqual(slabLandscape.hingeGap, 0)
        XCTAssertEqual(slabLandscape.effectiveReadingMode(preferred: .book), .scroll)
    }

    func testOuterLandscapeWithLateralRail() {
        let geometry = DuoGeometry(
            size: CGSize(width: 678, height: 466),
            safeArea: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 84),
            horizontalSizeClass: .compact,
            verticalSizeClass: .compact
        )
        XCTAssertEqual(geometry.canvas, .outer)
        XCTAssertTrue(geometry.isLateralChrome)
        XCTAssertTrue(geometry.isCompactHeight)
        XCTAssertFalse(geometry.isWideCanvas)
        XCTAssertFalse(geometry.isBookCanvas)
        XCTAssertEqual(geometry.lensBarHeight, 40)
        XCTAssertEqual(geometry.effectiveReadingMode(preferred: .book), .scroll)
    }

    func testInnerBookLandscapeGeometryAndHingeClearance() {
        let geometry = DuoGeometry(
            size: CGSize(width: 951, height: 669),
            safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        XCTAssertEqual(geometry.canvas, .innerBook)
        XCTAssertFalse(geometry.isLateralChrome)
        XCTAssertTrue(geometry.isCompactHeight)
        XCTAssertTrue(geometry.isWideCanvas)
        XCTAssertTrue(geometry.isBookCanvas)
        XCTAssertEqual(geometry.hingeX, 475.5, accuracy: 0.001)
        XCTAssertEqual(geometry.hingeGap, 60)
        XCTAssertEqual(geometry.companionWidth, 475.5, accuracy: 0.001)
        XCTAssertEqual(geometry.lensBarHeight, 40)

        // Two-thumb bottom chrome stays strictly outside the 60 pt center hinge band.
        let leftHalfMaxX = 18 + geometry.utilityPillMaxWidth
        let rightHalfMinX = geometry.size.width - 18 - geometry.paneMaxChromeWidth
        XCTAssertLessThanOrEqual(leftHalfMaxX, geometry.hingeX - geometry.hingeGap / 2)
        XCTAssertGreaterThanOrEqual(rightHalfMinX, geometry.hingeX + geometry.hingeGap / 2)

        // Effective reading mode respects Book preference, Companion Split, and Library sidebar.
        XCTAssertEqual(geometry.effectiveReadingMode(preferred: .book), .book)
        XCTAssertEqual(geometry.effectiveReadingMode(preferred: .scroll), .scroll)
        XCTAssertEqual(geometry.effectiveReadingMode(preferred: .book, hasCompanionPanel: true), .scroll)
        XCTAssertEqual(geometry.effectiveReadingMode(preferred: .book, sidebarVisible: true), .scroll)

        let spreadWeb = geometry.webLayout(insets: EdgeInsets(top: 72, leading: 0, bottom: 86, trailing: 0), mode: .book)
        XCTAssertEqual(spreadWeb.mode, "spread")
        XCTAssertEqual(spreadWeb.hingeX, 475.5, accuracy: 0.001)
        XCTAssertEqual(spreadWeb.hingeGap, 60)
        XCTAssertEqual(spreadWeb.canvas, .innerBook)
        XCTAssertEqual(spreadWeb.payload["mode"] as? String, "spread")
        XCTAssertEqual(spreadWeb.payload["canvas"] as? String, "inner-book")

        let scrollWeb = geometry.webLayout(insets: EdgeInsets(top: 72, leading: 0, bottom: 86, trailing: 0), mode: .scroll)
        XCTAssertEqual(scrollWeb.mode, "scroll")
        XCTAssertEqual(scrollWeb.hingeX, 0)
        XCTAssertEqual(scrollWeb.hingeGap, 0)
    }

    func testDisplayZoomInnerBookGeometryAndHingeClearance() {
        let geometry = DuoGeometry(
            size: CGSize(width: 890, height: 626),
            safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        XCTAssertEqual(geometry.canvas, .innerBook)
        XCTAssertTrue(geometry.isBookCanvas)
        XCTAssertTrue(geometry.isWideCanvas)
        XCTAssertTrue(geometry.isCompactHeight)
        XCTAssertEqual(geometry.hingeX, 445, accuracy: 0.001)
        XCTAssertEqual(geometry.hingeGap, 60)
        XCTAssertEqual(geometry.effectiveReadingMode(preferred: .book), .book)

        let leftHalfMaxX = 18 + geometry.utilityPillMaxWidth
        let rightHalfMinX = geometry.size.width - 18 - geometry.paneMaxChromeWidth
        XCTAssertLessThanOrEqual(leftHalfMaxX, geometry.hingeX - geometry.hingeGap / 2)
        XCTAssertGreaterThanOrEqual(rightHalfMinX, geometry.hingeX + geometry.hingeGap / 2)
    }

    /// iOS stands the reader's bars down one side of the inner screen, and which side
    /// depends on how the phone was turned. The fold doesn't move.
    func testBarsDownOneSideNeverMoveTheSpineOffTheFold() {
        let rails: [(leading: CGFloat, trailing: CGFloat)] = [(0, 0), (0, 84), (84, 0), (10, 31)]
        for size in [CGSize(width: 951, height: 669), CGSize(width: 890, height: 626)] {
            for foldX in [nil, size.width / 2] as [CGFloat?] {
                for rail in rails {
                    let insets = EdgeInsets(top: 24, leading: rail.leading, bottom: 20, trailing: rail.trailing)
                    let geometry = DuoGeometry(size: size, safeArea: insets, horizontalSizeClass: .regular,
                                               verticalSizeClass: .regular, foldX: foldX)
                    let fold = size.width / 2
                    XCTAssertEqual(geometry.canvas, .innerBook)
                    XCTAssertEqual(geometry.hingeX, fold, accuracy: 0.001)
                    // The pane starts at the leading bar and its far edge is the fold.
                    XCTAssertEqual(rail.leading + geometry.companionWidth, fold, accuracy: 0.001)

                    let web = geometry.webLayout(insets: insets, mode: .book)
                    XCTAssertEqual(web.hingeX, fold, accuracy: 0.001)
                    XCTAssertEqual(web.left, rail.leading)
                    XCTAssertEqual(web.right, rail.trailing)

                    // Nothing at the foot of the page reaches over the fold's gutter.
                    let widest = max(geometry.paneMaxChromeWidth, geometry.statusCardMaxWidth)
                    XCTAssertLessThanOrEqual(rail.leading + 18 + geometry.utilityPillMaxWidth, fold - geometry.hingeGap / 2)
                    XCTAssertGreaterThanOrEqual(size.width - rail.trailing - 18 - widest, fold + geometry.hingeGap / 2)
                }
            }
        }
    }

    /// Where iOS says the fold is wins over the middle of the frame.
    func testTheFoldIOSReportsWinsOverTheMiddle() {
        let geometry = DuoGeometry(size: CGSize(width: 900, height: 669), safeArea: EdgeInsets(),
                                   horizontalSizeClass: .regular, verticalSizeClass: .regular, foldX: 475.5)
        XCTAssertEqual(geometry.hingeX, 475.5)
        XCTAssertEqual(geometry.companionWidth, 475.5)
        XCTAssertEqual(geometry.webLayout(insets: EdgeInsets(), mode: .book).hingeX, 475.5)
    }

    /// The crease as it's drawn: its darkest line lies on the fold, in every theme,
    /// with the shadow around it and without, beside the bars and between them.
    func testTheCreaseIsDrawnOnTheFold() throws {
        let size = CGSize(width: 951, height: 669)
        for theme in [Theme.paper, .white, .sepia, .dusk, .night] {
            for (leading, trailing) in [(0, 0), (0, 84), (84, 0)] as [(CGFloat, CGFloat)] {
                for companion in [false, true] {
                    let view = CreaseOnFold(companion: companion)
                        .environment(\.palette, theme.palette)
                        .environment(\.horizontalSizeClass, .regular)
                        .environment(\.verticalSizeClass, .regular)
                    let (centre, spread) = try crease(in: view, size: size, leading: leading, trailing: trailing)
                    let name = "\(theme), bars \(leading)/\(trailing), \(companion ? "companion" : "spread")"
                    XCTAssertEqual(centre, 475.5, accuracy: 0.5, "The crease is off the fold: \(name)")
                    XCTAssertLessThanOrEqual(spread, 28, "More than the crease was drawn: \(name)")
                }
            }
        }
    }

    /// The reader's own arrangement of the crease, on a plain page.
    private struct CreaseOnFold: View {
        let companion: Bool
        @Environment(\.palette) private var palette
        @Environment(\.horizontalSizeClass) private var horizontal
        @Environment(\.verticalSizeClass) private var vertical

        var body: some View {
            GeometryReader { proxy in
                let geometry = DuoGeometry.from(proxy: proxy, horizontalSizeClass: horizontal, verticalSizeClass: vertical)
                HStack(spacing: 0) {
                    if companion {
                        Color.clear
                            .frame(width: geometry.companionWidth)
                            .overlay(alignment: .trailing) { SpineCreaseOverlay(showDivider: true) }
                            .zIndex(1)
                    }
                    ZStack {
                        Color.clear
                        if !companion { SpineCreaseOverlay().onHinge(of: geometry) }
                    }
                }
            }
            .background { palette.bg.ignoresSafeArea() }
        }
    }

    /// The weighted middle and the width of whatever is drawn on the page, in points.
    private func crease(in view: some View, size: CGSize, leading: CGFloat, trailing: CGFloat) throws -> (CGFloat, CGFloat) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let host = UIHostingController(rootView: view)
        host.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: leading, bottom: 0, right: trailing)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        // The window's own insets, a notch's, count as bars too: take them off.
        host.additionalSafeAreaInsets.left += leading - host.view.safeAreaInsets.left
        host.additionalSafeAreaInsets.right += trailing - host.view.safeAreaInsets.right
        window.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            host.view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        // One row, a third of the way down.
        let row = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(x: 0, y: 669, width: size.width * 3, height: 1)))
        var pixels = [UInt8](repeating: 0, count: row.width * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: row.width, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: row.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(row, in: CGRect(x: 0, y: 0, width: row.width, height: 1))
            return true
        }
        XCTAssertTrue(drawn)
        let light = (0 ..< row.width).map { x in (0 ..< 3).reduce(0) { $0 + Int(pixels[x * 4 + $1]) } }
        let marks = light.indices.filter { abs(light[$0] - light[0]) > 3 }
        let first = try XCTUnwrap(marks.first, "Nothing was drawn"), last = try XCTUnwrap(marks.last)
        let weight = marks.reduce(0) { $0 + abs(light[$1] - light[0]) }
        let moment = marks.reduce(0.0) { $0 + (Double($1) + 0.5) * Double(abs(light[$1] - light[0])) }
        return (moment / Double(weight) / 3, CGFloat(last - first + 1) / 3)
    }

    func testInnerUprightPortraitGeometry() {
        let geometry = DuoGeometry(
            size: CGSize(width: 669, height: 951),
            safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        XCTAssertEqual(geometry.canvas, .innerPortrait)
        XCTAssertTrue(geometry.isWideCanvas)
        XCTAssertFalse(geometry.isBookCanvas)
        XCTAssertFalse(geometry.isCompactHeight)
        XCTAssertFalse(geometry.isLateralChrome)
        XCTAssertEqual(geometry.hingeX, 0)
        XCTAssertEqual(geometry.hingeGap, 0)
        XCTAssertEqual(geometry.lensBarHeight, 46)
        XCTAssertEqual(geometry.effectiveReadingMode(preferred: .book), .scroll)
    }

    func testInnerSplitViewPaneGeometry() {
        let leftPane = DuoGeometry(
            size: CGSize(width: 475, height: 669),
            safeArea: EdgeInsets(top: 0, leading: 84, bottom: 20, trailing: 0),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        let rightPane = DuoGeometry(
            size: CGSize(width: 475, height: 669),
            safeArea: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 84),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        let contentPane = DuoGeometry(
            size: CGSize(width: 385, height: 669),
            safeArea: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 84),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )

        for pane in [leftPane, rightPane, contentPane] {
            XCTAssertEqual(pane.canvas, .splitPane)
            XCTAssertTrue(pane.isLateralChrome)
            XCTAssertTrue(pane.isCompactHeight)
            XCTAssertFalse(pane.isWideCanvas)
            XCTAssertFalse(pane.isBookCanvas)
            XCTAssertEqual(pane.hingeX, 0)
            XCTAssertEqual(pane.hingeGap, 0)
            XCTAssertEqual(pane.effectiveReadingMode(preferred: .book), .scroll)
        }
    }

    func testSpreadStateFolioFormatting() {
        XCTAssertEqual(SpreadState().folioLabel, "")
        XCTAssertEqual(SpreadState().spokenFolio, "")

        let twoPage = SpreadState(active: true, spread: 1, spreads: 9, leftPage: 3, rightPage: 4, totalPages: 18)
        XCTAssertEqual(twoPage.folioLabel, "p. 3–4 / 18")
        XCTAssertEqual(twoPage.spokenFolio, "Pages 3 to 4 of 18")

        let trailingOdd = SpreadState(active: true, spread: 8, spreads: 9, leftPage: 17, rightPage: 18, totalPages: 17)
        XCTAssertEqual(trailingOdd.folioLabel, "p. 17 / 17")
        XCTAssertEqual(trailingOdd.spokenFolio, "Page 17 of 17")

        let singlePage = SpreadState(active: true, spread: 0, spreads: 1, leftPage: 1, rightPage: 1, totalPages: 1)
        XCTAssertEqual(singlePage.folioLabel, "p. 1 / 1")
        XCTAssertEqual(singlePage.spokenFolio, "Page 1 of 1")
    }

    func testIPadPortraitAndMultitaskingGeometry() {
        // iPad mini (744×1133), iPad 11" (834×1210), iPad 13" (1032×1376), and 13" 1/2 Split View (683×1032)
        for size in [
            CGSize(width: 744, height: 1133),
            CGSize(width: 834, height: 1210),
            CGSize(width: 1032, height: 1376),
            CGSize(width: 683, height: 1032),
        ] {
            let geometry = DuoGeometry(
                size: size,
                safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
                horizontalSizeClass: .regular,
                verticalSizeClass: .regular
            )
            XCTAssertEqual(geometry.canvas, .innerPortrait, "Expected portrait wide canvas for \(size)")
            XCTAssertTrue(geometry.isWideCanvas)
            XCTAssertFalse(geometry.isBookCanvas)
            XCTAssertFalse(geometry.isCompactHeight)
            XCTAssertEqual(geometry.hingeGap, 0)
            XCTAssertEqual(geometry.lensBarHeight, 46)
            XCTAssertEqual(geometry.effectiveReadingMode(preferred: .book), .scroll)
        }

        // Slide Over / 1/3 Split View on iPad (320×834, 375×1032)
        for size in [CGSize(width: 320, height: 834), CGSize(width: 375, height: 1032)] {
            let slideOver = DuoGeometry(
                size: size,
                safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
                horizontalSizeClass: .compact,
                verticalSizeClass: .regular
            )
            XCTAssertEqual(slideOver.canvas, .compact)
            XCTAssertFalse(slideOver.isWideCanvas)
            XCTAssertFalse(slideOver.isBookCanvas)
            XCTAssertEqual(slideOver.effectiveReadingMode(preferred: .book), .scroll)
        }
    }

    func testIPadLandscapeBookCanvasProportionsAndCompanionWidth() {
        // iPad mini (1133×744), iPad 11" (1210×834), iPad 13" (1376×1032)
        let cases: [(size: CGSize, expectedMinGap: CGFloat, expectedMaxCol: CGFloat)] = [
            (CGSize(width: 1133, height: 744), 96, 480),
            (CGSize(width: 1210, height: 834), 112, 500),
            (CGSize(width: 1376, height: 1032), 150, 540),
        ]
        for item in cases {
            let geometry = DuoGeometry(
                size: item.size,
                safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
                horizontalSizeClass: .regular,
                verticalSizeClass: .regular
            )
            XCTAssertEqual(geometry.canvas, .innerBook, "Expected book canvas for \(item.size)")
            XCTAssertTrue(geometry.isWideCanvas)
            XCTAssertTrue(geometry.isBookCanvas)
            XCTAssertFalse(geometry.isCompactHeight)
            XCTAssertEqual(geometry.lensBarHeight, 46)
            XCTAssertGreaterThanOrEqual(geometry.hingeGap, item.expectedMinGap)
            XCTAssertEqual(Int(geometry.hingeGap) % 2, 0, "Gap must be even so pad = gap / 2 is exact")

            let columnWidth = geometry.size.width / 2 - geometry.hingeGap
            XCTAssertGreaterThanOrEqual(columnWidth, 450)
            XCTAssertLessThanOrEqual(columnWidth, item.expectedMaxCol)

            // Companion pane stays poised (<= 420 pt) rather than swallowing half a 13" iPad.
            XCTAssertLessThanOrEqual(geometry.companionWidth, 420)
            XCTAssertGreaterThanOrEqual(geometry.companionWidth, 380)

            // Bottom two-thumb chrome clears the center spine gutter completely.
            let leftHalfMaxX = 18 + geometry.utilityPillMaxWidth
            let rightHalfMinX = geometry.size.width - 18 - geometry.paneMaxChromeWidth
            XCTAssertLessThanOrEqual(leftHalfMaxX, geometry.hingeX - geometry.hingeGap / 2)
            XCTAssertGreaterThanOrEqual(rightHalfMinX, geometry.hingeX + geometry.hingeGap / 2)
        }
    }

    func testDuoLayoutSettingPersistsAndResets() {
        let defaults = AppGroup.defaults
        let saved = defaults.object(forKey: "duoLayout")
        let settings = ReaderSettings.shared
        let previous = settings.duoLayout
        defer {
            settings.duoLayout = previous
            if let saved {
                defaults.set(saved, forKey: "duoLayout")
            } else {
                defaults.removeObject(forKey: "duoLayout")
            }
        }

        settings.duoLayout = .scroll
        XCTAssertEqual(defaults.string(forKey: "duoLayout"), "scroll")
        XCTAssertEqual(DuoReadingMode.scroll.webMode, "scroll")

        settings.duoLayout = .book
        XCTAssertEqual(defaults.string(forKey: "duoLayout"), "book")
        XCTAssertEqual(DuoReadingMode.book.webMode, "spread")

        settings.duoLayout = .scroll
        settings.reset()
        XCTAssertEqual(settings.duoLayout, .book)
        XCTAssertNil(defaults.object(forKey: "duoLayout"))
    }

    func testCompactLayoutSettingPersistsAndResets() {
        let defaults = AppGroup.defaults
        let saved = defaults.object(forKey: "compactLayout")
        let settings = ReaderSettings.shared
        let previous = settings.compactLayout
        defer {
            settings.compactLayout = previous
            if let saved {
                defaults.set(saved, forKey: "compactLayout")
            } else {
                defaults.removeObject(forKey: "compactLayout")
            }
        }

        settings.compactLayout = .book
        XCTAssertEqual(defaults.string(forKey: "compactLayout"), "book")

        settings.reset()
        XCTAssertEqual(settings.compactLayout, .scroll, "A phone scrolls until someone chooses pages")
        XCTAssertNil(defaults.object(forKey: "compactLayout"))
    }

    func testCompactCanvasesTurnOnePageAtATime() {
        let phone = DuoGeometry(
            size: CGSize(width: 402, height: 874),
            safeArea: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        let insets = EdgeInsets(top: 107, leading: 0, bottom: 108, trailing: 0)
        XCTAssertEqual(phone.effectiveReadingMode(preferred: .book), .scroll)
        XCTAssertEqual(phone.effectiveReadingMode(preferred: .scroll, compact: .book), .book)

        let pages = phone.webLayout(insets: insets, mode: .book)
        XCTAssertEqual(pages.mode, "paged")
        XCTAssertEqual(pages.hingeX, 0)
        XCTAssertEqual(pages.hingeGap, 0)
        XCTAssertTrue(pages.turnsPages)

        let scroll = phone.webLayout(insets: insets, mode: .scroll)
        XCTAssertEqual(scroll.mode, "scroll")
        XCTAssertFalse(scroll.turnsPages)

        // The unfolded canvas keeps its own choice, and a pane beside the page scrolls.
        let book = DuoGeometry(
            size: CGSize(width: 951, height: 669),
            safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        XCTAssertEqual(book.effectiveReadingMode(preferred: .scroll, compact: .book), .scroll)
        XCTAssertEqual(book.effectiveReadingMode(preferred: .book, compact: .scroll), .book)
        XCTAssertEqual(book.effectiveReadingMode(preferred: .book, compact: .book, hasCompanionPanel: true), .scroll)
        XCTAssertEqual(book.webLayout(insets: insets, mode: .book).mode, "spread")
    }

    @MainActor
    func testReaderSessionReopensSameArticleAfterClose() async throws {
        let library = Library.shared
        guard let record = library.addSample(),
              let content = library.content(record.id) else {
            return XCTFail("Sample article missing from test bundle")
        }
        let session = ReaderSession(controller: ReaderController())
        let settings = ReaderSettings.shared.web(.light)
        let access: [String: Any] = ["ready": false, "consent": false]
        let insets = EdgeInsets(top: 107, leading: 0, bottom: 108, trailing: 0)

        func openSample(lens: String) {
            var webSettings = settings
            webSettings["lens"] = lens
            session.requestOpen(record.id) { stillCurrent in
                guard stillCurrent() else { return }
                _ = await session.controller.open(
                    record,
                    content: content,
                    notes: library.notes(record.id),
                    position: library.position(record.id),
                    settings: webSettings,
                    access: access,
                    insets: insets
                )
                guard stillCurrent() else { return }
                session.shown = true
            }
        }

        // First open in Skim.
        openSample(lens: "skim")
        await session.settle()
        XCTAssertTrue(session.shown)
        XCTAssertTrue(session.controller.isOpen)
        XCTAssertEqual(session.activeID, record.id)

        // Close (compact Back) and immediately reopen the same article in Outline,
        // mirroring ChapterThenLensJourney.testContinueReadingInOutline.
        session.close()
        session.markPresentationIfNeeded(for: record.id)
        openSample(lens: "outline")
        // Duplicate request while opening is a no-op and must not cancel the open.
        openSample(lens: "outline")
        await session.settle()

        XCTAssertTrue(session.shown, "Session stayed stuck on Opening after Back -> Continue reading")
        XCTAssertTrue(session.controller.isOpen)
        XCTAssertEqual(session.activeID, record.id)
        XCTAssertEqual(session.controller.articleID, record.id)

        session.close()
        await session.settle()
        XCTAssertFalse(session.shown)
        XCTAssertFalse(session.controller.isOpen)
    }

    @MainActor
    func testReaderControllerLocksScrollViewInBookSpreadMode() {
        let controller = ReaderController()
        let bookGeometry = DuoGeometry(
            size: CGSize(width: 951, height: 669),
            safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        let insets = EdgeInsets(top: 72, leading: 0, bottom: 86, trailing: 0)

        XCTAssertTrue(controller.webView.scrollView.isScrollEnabled)
        XCTAssertTrue(controller.webView.scrollView.bounces)

        controller.setLayout(bookGeometry.webLayout(insets: insets, mode: .book))
        XCTAssertFalse(controller.webView.scrollView.isScrollEnabled)
        XCTAssertFalse(controller.webView.scrollView.bounces)

        controller.setLayout(bookGeometry.webLayout(insets: insets, mode: .scroll))
        XCTAssertTrue(controller.webView.scrollView.isScrollEnabled)
        XCTAssertTrue(controller.webView.scrollView.bounces)

        let phone = DuoGeometry(
            size: CGSize(width: 402, height: 874),
            safeArea: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        controller.setLayout(phone.webLayout(insets: insets, mode: .book))
        XCTAssertFalse(controller.webView.scrollView.isScrollEnabled)
        controller.setLayout(phone.webLayout(insets: insets, mode: .scroll))
        XCTAssertTrue(controller.webView.scrollView.isScrollEnabled)

        controller.setLayout(bookGeometry.webLayout(insets: insets, mode: .book))
        XCTAssertFalse(controller.webView.scrollView.isScrollEnabled)
        controller.resetTransientUI()
        XCTAssertTrue(controller.webView.scrollView.isScrollEnabled)
        XCTAssertTrue(controller.webView.scrollView.bounces)
    }
}

extension DuoLayoutTests {
    /// A quick flick to the page before also reads as iOS 26's swipe back from
    /// anywhere on the screen, and closed the article about as often as not.
    @MainActor
    func testTurningPagesHoldsOffTheSwipeBack() throws {
        let reader = UIViewController()
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.pushViewController(reader, animated: false)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = navigation
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let swipe = try XCTUnwrap(navigation.interactiveContentPopGestureRecognizer)
        let edge = try XCTUnwrap(navigation.interactivePopGestureRecognizer)

        let page = PageContainer()
        page.turnsPages = true
        reader.view.addSubview(page)
        XCTAssertFalse(swipe.isEnabled, "Pages laid out before the reader is on the screen")
        XCTAssertTrue(edge.isEnabled, "The edge of the screen still leaves")

        page.turnsPages = false
        XCTAssertTrue(swipe.isEnabled, "Scroll has the swipe back")
        page.turnsPages = true
        XCTAssertFalse(swipe.isEnabled)

        page.removeFromSuperview()
        XCTAssertTrue(swipe.isEnabled, "The reader gives the swipe back when it leaves")
    }

    /// Beside the library's column, a swipe from the left edge brought the
    /// column in instead of the page before, whenever the page was slow to
    /// answer. UIKit's presentsWithGesture doesn't turn that swipe off.
    @MainActor
    func testTurningPagesHoldsOffTheLibraryColumnsSwipe() throws {
        let reader = UIViewController()
        let navigation = UINavigationController(rootViewController: reader)
        let split = UIViewController()
        split.addChild(navigation)
        split.view.addSubview(navigation.view)
        navigation.didMove(toParent: split)
        let column = UIScreenEdgePanGestureRecognizer()
        column.edges = .left
        let other = UIPanGestureRecognizer()
        split.view.addGestureRecognizer(column)
        split.view.addGestureRecognizer(other)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = split
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let back = try XCTUnwrap(navigation.interactivePopGestureRecognizer)

        let page = PageContainer()
        page.turnsPages = true
        reader.view.addSubview(page)
        XCTAssertFalse(column.isEnabled)
        XCTAssertTrue(back.isEnabled, "The swipe back from the edge stays")
        XCTAssertTrue(other.isEnabled, "Only swipes from the edge are held off")

        // A fold brings the column's swipe back on.
        column.isEnabled = true
        page.setNeedsLayout()
        page.layoutIfNeeded()
        XCTAssertFalse(column.isEnabled)

        page.turnsPages = false
        XCTAssertTrue(column.isEnabled, "Scroll has the column's swipe")
        page.turnsPages = true
        page.removeFromSuperview()
        XCTAssertTrue(column.isEnabled, "The reader gives the swipe back when it leaves")
    }

    func testBookStatusUsesChapterMinutesAndBookPercentage() {
        let spread = SpreadState(active: true, spread: 1, spreads: 8, leftPage: 3, rightPage: 4, totalPages: 16)
        let meter = Meter(fraction: 0.6, left: 12)
        let pages = ReaderView.bookStatus(index: 3, ratio: 0.31, meter: meter, spread: spread)
        XCTAssertEqual(pages.shown, "Ch. 4 · p. 3–4 / 16")
        XCTAssertEqual(pages.spoken, "Chapter 4. Pages 3 to 4 of 16")
        let scroll = ReaderView.bookStatus(index: 3, ratio: 0.314, meter: meter, spread: SpreadState())
        XCTAssertEqual(scroll.shown, "Ch. 4 · 12 min left · 31%")
        XCTAssertEqual(scroll.spoken, "Chapter 4. 12 minutes left. 31 percent of book")
        XCTAssertEqual(ReaderView.bookStatus(index: 0, ratio: 0, meter: Meter(), spread: SpreadState()).shown, "Ch. 1 · 0%")
        XCTAssertEqual(ReaderView.bookStatus(index: 1, ratio: 0.5, meter: Meter(finished: true),
                                             spread: SpreadState()).shown, "Ch. 2 · End of chapter · 50%")
    }

    func testCompanionTabsFollowDocumentKind() {
        XCTAssertEqual(CompanionTab.options(isBook: false), [.contents, .notes, .chat])
        XCTAssertEqual(CompanionTab.options(isBook: true), [.bookMap, .contents, .chat, .highlights, .search])
        for book in [true, false] {
            let tabs = CompanionTab.options(isBook: book)
            XCTAssertEqual(Set(tabs.map { $0.panel.id }).count, tabs.count)
            for tab in tabs {
                XCTAssertEqual(CompanionTab.selected(tab.panel, isBook: book), tab)
            }
        }
        XCTAssertNil(CompanionTab.selected(.notes, isBook: true))
        XCTAssertNil(CompanionTab.selected(.bookMap, isBook: false))
        XCTAssertNil(CompanionTab.selected(.footnote(Footnote(anchor: "fn1", label: "1", text: "Source")), isBook: true))
    }

    func testJumpHistoryKeepsSeparatePlacesWithinOneChapterAndResetsOnClose() {
        let controller = ReaderController()
        let first = BookPlace(chapterId: "a", chapterIndex: 0, chapterTitle: "One", n: 19, letter: 7, ratio: 0.2)
        let second = BookPlace(chapterId: "a", chapterIndex: 0, chapterTitle: "One", n: 42, ratio: 0.5)
        let third = BookPlace(chapterId: "b", chapterIndex: 1, chapterTitle: "Two", n: nil, ratio: 0)
        for place in [first, first, second, third] { controller.remember(place) }
        XCTAssertEqual(controller.jumpBackStack.popLast(), third)
        XCTAssertEqual(controller.jumpBackStack.popLast(), second)
        XCTAssertEqual(controller.jumpBackStack, [first])
        XCTAssertEqual(first.position["letter"] as? Int, 7)
        XCTAssertNil(third.position["n"])
        controller.resetTransientUI()
        XCTAssertTrue(controller.jumpBackStack.isEmpty)
    }

    func testBookReaderOpensNumberedSentencesAndRestoresChapterLens() async throws {
        let url = "https://example.org/books/\(UUID().uuidString)"
        let entries = ["Spring", "Sea"].enumerated().map { index, title in
            BookChapterEntry(id: "ch-\(index)", index: index, title: title, part: "Water", words: 20)
        }
        let meta = BookMeta(url: url, title: "A River", sourceFormat: "markdown", bookMode: .fiction,
                            words: 40, chapterCount: 2)
        let manifest = BookManifest(meta: meta, chapters: entries)
        let chapters = entries.map {
            BookChapterContent(bookUrl: url, chapterId: $0.id, index: $0.index, title: $0.title,
                words: 20, blocks: ["<p>The \($0.title) turned <em>blue</em>.</p>", "<p>Rain followed.</p>"])
        }
        let library = Library.shared
        let record = try library.saveBook(manifest: manifest, chapters: chapters)
        defer { library.remove(record.id) }
        library.saveChapterProgress(record.id, chapterId: "ch-1", ratio: 0, finished: false, lens: "skim")
        let controller = ReaderController()
        var settings = ReaderSettings.shared.web(.light)
        settings["lens"] = "outline"
        settings["autoRead"] = false
        for index in 0...1 {
            let opened = await controller.openBookChapter(record, manifest: manifest, index: index,
                settings: settings, access: ["ready": false, "consent": false], insets: EdgeInsets(), layout: nil)
            XCTAssertTrue(opened)
            XCTAssertEqual(controller.currentChapterID, entries[index].id)
            XCTAssertEqual(controller.currentBookPart, "Water")
            XCTAssertEqual(controller.lens, index == 0 ? .read : .skim)
            let sentences = await controller.currentChapterSentences()
            XCTAssertEqual(sentences, ["The \(entries[index].title) turned blue.", "Rain followed."])
        }
        XCTAssertEqual(library.position(record.id)?["chapter"] as? String, "ch-1")
        XCTAssertEqual(controller.bookRatio, 0.5, accuracy: 0.001)
        await controller.close()
        controller.resetTransientUI()
        XCTAssertFalse(controller.isBook)
    }
}

// MARK: Bottom chrome in the corners

extension DuoLayoutTests {
    /// The edge of the glass in a rounded corner: how far in from the side it lies at
    /// 0, 5, 10… points up from the foot. Read off the simulator's own framebuffer masks
    /// (Xcode 27.3), so Apple's continuous curve is in it, not a circle of the same radius.
    private enum Corner {
        static let duoInner: [CGFloat] = [62.9, 31.6, 22.5, 16.5, 12.0, 8.5, 5.9, 3.7, 2.3, 1.3, 0.7, 0.3, 0.1, 0]
        static let iPhone17Pro: [CGFloat] = [75.3, 39.2, 28.6, 21.6, 16.5, 12.5, 9.3, 6.8, 4.8, 3.2, 2.1, 1.3, 0.7, 0.4, 0.2, 0]

        /// The least glass between a circle in the corner and the curve.
        static func clearance(_ outline: [CGFloat], side: CGFloat, foot: CGFloat, diameter: CGFloat, scale: CGFloat = 1) -> CGFloat {
            let radius = diameter / 2
            let points = outline.enumerated().map { CGPoint(x: $1 * scale, y: CGFloat($0) * 5 * scale) }
            return zip(points, points.dropFirst()).flatMap { a, b in
                (0...10).map { step -> CGFloat in
                    let t = CGFloat(step) / 10
                    return hypot(a.x + (b.x - a.x) * t - side - radius, a.y + (b.y - a.y) * t - foot - radius) - radius
                }
            }.min() ?? 0
        }
    }

    private func geometry(
        _ width: CGFloat, _ height: CGFloat, bottom: CGFloat, leading: CGFloat = 0, trailing: CGFloat = 0,
        _ horizontal: UserInterfaceSizeClass = .regular, _ vertical: UserInterfaceSizeClass = .regular
    ) -> DuoGeometry {
        DuoGeometry(
            size: CGSize(width: width, height: height),
            safeArea: EdgeInsets(top: 24, leading: leading, bottom: bottom, trailing: trailing),
            horizontalSizeClass: horizontal,
            verticalSizeClass: vertical
        )
    }

    /// The chat button is as far from the foot of the screen as from its side, and clear of
    /// the curve, the home indicator and the fold. It used to be 28 pt up and 18 pt in.
    func testBookCanvasChromeNestsInTheCorners() {
        let side = DuoGeometry.chromeCornerInset
        XCTAssertEqual(side, 18)
        // Display Zoom draws the same glass with fewer points, so its corner is smaller in them.
        for (width, height, scale) in [(951.0, 669.0, 1.0), (890, 626, 890.0 / 951)] {
            let book = geometry(width, height, bottom: 20)
            let foot = book.safeArea.bottom + book.chromeBottomPadding
            XCTAssertEqual(foot, 18, "\(width)")
            XCTAssertEqual(foot, side, "\(width)")
            XCTAssertEqual(book.chromeHeight, 48)

            let gap = Corner.clearance(Corner.duoInner, side: side, foot: foot, diameter: book.chromeHeight, scale: scale)
            XCTAssertGreaterThanOrEqual(gap, 12, "Too near the corner’s curve at \(width)")
            XCTAssertLessThanOrEqual(gap, side, "Adrift of the corner’s curve at \(width)")

            // Clear of the indicator whatever its width, so the lens bar may reach over it.
            XCTAssertGreaterThanOrEqual(foot - DuoGeometry.homeIndicatorTop, 5)

            // Both halves stay out of the fold.
            XCTAssertLessThanOrEqual(side + book.utilityPillMaxWidth, book.hingeX - book.hingeGap / 2)
            XCTAssertGreaterThanOrEqual(book.size.width - side - book.paneMaxChromeWidth, book.hingeX + book.hingeGap / 2)
        }

        for (width, height) in [(1133.0, 744.0), (1210, 834), (1376, 1032)] {
            let pad = geometry(width, height, bottom: 20)
            XCTAssertEqual(pad.safeArea.bottom + pad.chromeBottomPadding, side, "iPad \(width)")
            XCTAssertEqual(pad.chromeHeight, 54)
        }
    }

    func testCompactChromeSitsLowAndClearOfTheHomeIndicator() {
        let phone = geometry(402, 874, bottom: 34, .compact)
        XCTAssertEqual(phone.chromeBottomFromEdge(safeBottom: 34), 21)
        XCTAssertEqual(phone.chromeBottomPadding, -13)
        // On a phone the dock keeps its 14 pt sides, for the lenses' names.
        XCTAssertGreaterThanOrEqual(
            Corner.clearance(Corner.iPhone17Pro, side: 14, foot: 21, diameter: phone.chromeHeight), 9)

        let others = [
            geometry(956, 440, bottom: 21, leading: 59, trailing: 59, .regular, .compact),
            geometry(466, 678, bottom: 20, trailing: 84, .compact),
            geometry(678, 466, bottom: 20, trailing: 84, .compact, .compact),
            geometry(475, 669, bottom: 20, leading: 84, .compact),
            geometry(669, 951, bottom: 20),
            geometry(834, 1210, bottom: 20),
        ]
        for screen in others {
            XCTAssertEqual(screen.safeArea.bottom + screen.chromeBottomPadding, 18, "\(screen.size)")
        }
        for screen in others + [phone] {
            XCTAssertGreaterThanOrEqual(
                screen.safeArea.bottom + screen.chromeBottomPadding - DuoGeometry.homeIndicatorTop, 5, "\(screen.size)")
        }

        // With a home button, there is no indicator and no curve.
        XCTAssertEqual(geometry(375, 667, bottom: 0, .compact).chromeBottomPadding, 12)
    }

    /// The keyboard counts as safe area: reaching into that would put the chrome behind it.
    func testChromeRidesOverTheKeyboard() {
        for screen in [geometry(951, 669, bottom: 320), geometry(402, 874, bottom: 336, .compact), geometry(1210, 834, bottom: 69)] {
            XCTAssertEqual(screen.chromeBottomPadding, 8, "\(screen.size)")
        }
    }

    /// The page ends just over the chrome, wherever the chrome sits, and the fade reaches past both.
    func testPageEndsJustOverTheChrome() {
        for (screen, inset) in [
            (geometry(951, 669, bottom: 20), 76.0),
            (geometry(890, 626, bottom: 20), 76),
            (geometry(1210, 834, bottom: 20), 84),
            (geometry(402, 874, bottom: 34, .compact), 87),
            (geometry(375, 667, bottom: 0, .compact), 70),
            (geometry(951, 669, bottom: 320), 386),
        ] {
            let safe = screen.safeArea.bottom
            XCTAssertEqual(screen.pageBottomInset(safeBottom: safe), inset, "\(screen.size)")
            let chromeTop = safe + screen.chromeBottomPadding + screen.chromeHeight
            XCTAssertEqual(inset - chromeTop, screen.isCompactHeight ? 10 : 12, "\(screen.size)")
            XCTAssertGreaterThan(screen.bottomShadeHeight, inset, "\(screen.size)")
        }
    }
}
