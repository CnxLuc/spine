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
}
