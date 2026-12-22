import Testing
import CoreGraphics
@testable import Control

/// The control screen picks its arrangement from the space it measures. The
/// sizes here are the content areas each device reports, inside its bars.
struct ControlScreenLayoutTests {
    private func layout(_ width: CGFloat, _ height: CGFloat, fold: CGRect? = nil, regular: Bool = false) -> ControlScreenLayout {
        ControlScreenLayout(size: CGSize(width: width, height: height), fold: fold, isRegular: regular)
    }

    @Test func phonesStackInPortraitAndSpreadInLandscape() {
        #expect(!layout(375, 603).isLandscape)
        #expect(!layout(402, 754).isLandscape)
        #expect(layout(750, 330).isLandscape)
    }

    @Test func aNarrowButShortSpaceStillStacks() {
        // iPhone Duo's outer display is shorter than any phone but no wider.
        #expect(!layout(382, 562).isLandscape)
    }

    @Test func aTallEnoughWideSpaceKeepsTheStack() {
        let largePadLandscape = layout(1366, 950, regular: true)
        #expect(!largePadLandscape.isLandscape)
        #expect(largePadLandscape.scale == 1.4)
    }

    @Test func largerControlsNeedATallerSpaceToStack() {
        // iPad mini in landscape: tall enough for a phone-sized stack only.
        #expect(layout(1158, 682, regular: true).isLandscape)
        #expect(!layout(1158, 682).isLandscape)
    }

    @Test func aShortWideSpaceSpreadsWhateverTheSizeClass() {
        let duoInnerWide = layout(867, 553, regular: true)
        #expect(duoInnerWide.isLandscape)
        #expect(duoInnerWide.scale == 1.4)
    }

    @Test func regularSizeClassesAloneDoNotMakeItLarge() {
        #expect(layout(669, 835, regular: true).scale == 1.4)
        #expect(layout(669, 835, regular: false).scale == 1)
        #expect(layout(400, 835, regular: true).scale == 1)
    }

    @Test func aFoldAcrossGivesTheControlsTheLowerHalf() {
        let fold = CGRect(x: 0, y: 373.5, width: 669, height: 40)
        let folded = layout(669, 835, fold: fold, regular: true)
        #expect(folded.fold == fold)
        #expect(folded.isLandscape)
        #expect(folded.scale == 1.4)
        #expect(folded.controlsLeading == 0)

        let halves = ControlScreenLayout.halves(of: CGRect(x: 0, y: 0, width: 669, height: 835), around: fold)
        #expect(halves.readout == CGRect(x: 0, y: 0, width: 669, height: 373.5))
        #expect(halves.controls == CGRect(x: 0, y: 413.5, width: 669, height: 421.5))
    }

    @Test func aFoldDownTheMiddleGivesTheControlsTheTrailingHalf() {
        let fold = CGRect(x: 455.5, y: -82, width: 40, height: 669)
        let folded = layout(867, 553, fold: fold, regular: true)
        #expect(folded.fold == fold)
        // The half is phone-sized, so it lays out like one.
        #expect(!folded.isLandscape)
        #expect(folded.scale == 1)
        #expect(folded.controlsLeading == 495.5)
    }

    @Test func aFoldTooNearAnEdgeIsIgnored() {
        let folded = layout(382, 564, fold: CGRect(x: 0, y: 375.5, width: 669, height: 40))
        #expect(folded.fold == nil)
        #expect(!folded.isLandscape)
    }

    @Test func aPageSeesTheFoldInItsOwnSpace() {
        let fold = CGRect(x: 0, y: 373.5, width: 669, height: 40)
        let page = layout(669, 835, fold: fold, regular: true).inPage(at: -8)
        #expect(page.fold == CGRect(x: 0, y: 381.5, width: 669, height: 40))
    }
}
