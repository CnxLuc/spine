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
        XCTAssertEqual(geometry.halfWidth, 475)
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
