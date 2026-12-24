import XCTest
import Chromabase
@testable import negaflowApp

final class CustomControlAccessibilityTests: XCTestCase {
    func testToneCurveKeyboardEditingKeepsPointOrderAndBounds() {
        var points: [CurvePoint] = []
        var selectedIndex: Int?

        ToneCurvePointEditing.ensureSelection(points: &points, selectedIndex: &selectedIndex)
        XCTAssertEqual(points.count, 3)
        XCTAssertEqual(selectedIndex, 1)

        ToneCurvePointEditing.nudge(
            points: &points,
            selectedIndex: &selectedIndex,
            direction: .left,
            step: 1
        )
        XCTAssertEqual(points[1].x, 0.01, accuracy: 0.0001)
        ToneCurvePointEditing.nudge(
            points: &points,
            selectedIndex: &selectedIndex,
            direction: .up,
            step: 1
        )
        XCTAssertEqual(points[1].y, 1, accuracy: 0.0001)
    }

    func testToneCurveClickBesideAnExistingPointMovesItInsteadOfStacking() {
        var points = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.5), CurvePoint(x: 1, y: 1)]
        XCTAssertEqual(ToneCurvePointEditing.place(CurvePoint(x: 1, y: 0.2), points: &points), 2)
        XCTAssertEqual(ToneCurvePointEditing.place(CurvePoint(x: 0, y: 0.3), points: &points), 0)
        XCTAssertEqual(ToneCurvePointEditing.place(CurvePoint(x: 0.505, y: 0.9), points: &points), 1)
        XCTAssertEqual(points, [CurvePoint(x: 0, y: 0.3), CurvePoint(x: 0.5, y: 0.9), CurvePoint(x: 1, y: 0.2)])
        XCTAssertEqual(ToneCurvePointEditing.place(CurvePoint(x: 0.75, y: 0.6), points: &points), 2)
        XCTAssertEqual(points.map(\.x), [0, 0.5, 0.75, 1])
    }

    func testToneCurveAddAndDeleteOperateOnInternalPoint() {
        var points = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
        var selectedIndex: Int?

        ToneCurvePointEditing.addPoint(points: &points, selectedIndex: &selectedIndex)
        XCTAssertEqual(points.map(\.x), [0, 0.5, 1])
        XCTAssertEqual(selectedIndex, 1)

        ToneCurvePointEditing.deleteSelected(points: &points, selectedIndex: &selectedIndex)
        XCTAssertEqual(points.map(\.x), [0, 1])
    }

    func testCropKeyboardEditingClampsAndPreservesAspectRatio() {
        let rect = CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.2)
        let moved = CropAccessibilityEditing.move(rect, dx: -1, dy: 1)
        XCTAssertEqual(moved.minX, 0, accuracy: 0.0001)
        XCTAssertEqual(moved.maxY, 1, accuracy: 0.0001)

        let resized = CropAccessibilityEditing.resize(rect, scaleDelta: 0.5)
        XCTAssertEqual(resized.width / resized.height, 2, accuracy: 0.0001)
        XCTAssertEqual(resized.midX, rect.midX, accuracy: 0.0001)
        XCTAssertEqual(resized.midY, rect.midY, accuracy: 0.0001)
    }

    func testFilmstripHeightKeyboardAdjustmentUsesProductBounds() {
        XCTAssertEqual(FilmstripSizing.clampedHeight(80, minimum: 112, maximum: 340), 112)
        XCTAssertEqual(FilmstripSizing.clampedHeight(400, minimum: 112, maximum: 340), 340)
        XCTAssertEqual(FilmstripSizing.clampedHeight(200, minimum: 112, maximum: 340), 200)
    }

    @MainActor
    func testHistogramAccessibilityAdjustmentUsesRegionLimits() {
        let frame = ScanFrame(
            scanIndex: 1,
            rawScanURL: URL(fileURLWithPath: "/tmp/a.tiff"),
            filmType: .colorNegative
        )
        HistogramToneRegion.exposure.apply(to: frame, value: 99)
        HistogramToneRegion.shadow.apply(to: frame, value: -99)

        // 히스토그램 드래그도 슬라이더와 같은 범위를 써야 한다 — 값을 박아 두면 범위를 넓혔을 때
        // 조작 경로마다 상한이 갈린다(노출은 세 곳에 따로 하드코딩되어 있었다).
        XCTAssertEqual(frame.params.exposure, DevelopToneRange.exposure.upperBound)
        XCTAssertEqual(frame.params.shadow, -1)
    }

    func testAccessibilityStringsExistForEverySupportedLanguage() {
        let keys: [AppAccessibilityPhrase] = [
            .input, .output, .curvePointValueFormat, .previousPoint, .nextPoint,
            .addPoint, .deletePoint, .previousRegion, .nextRegion, .moveLeft,
            .moveRight, .moveUp, .moveDown, .cropValueFormat, .filmstripHeightValueFormat,
            .selected, .notSelected, .on, .off, .active, .inactive, .select,
            .activate, .deactivate, .turnOn, .turnOff
        ]
        for language in AppLanguage.allCases where language != .system {
            for key in keys {
                XCTAssertFalse(AppLocalization.accessibilityText(key, language: language).isEmpty)
            }
        }
    }
}
