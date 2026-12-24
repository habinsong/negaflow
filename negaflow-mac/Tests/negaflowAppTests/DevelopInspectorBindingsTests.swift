import XCTest
import Chromabase
import ScannerKit
@testable import negaflowApp

@MainActor
final class DevelopInspectorBindingsTests: XCTestCase {
    func testGrainMendDefaultsUseMaximumSensitivityAndMicroSpecksInBothModes() {
        let frame = Self.makeFrame()

        XCTAssertEqual(frame.defectAutoSensitivity, GrainMendSensitivity.automaticRange.upperBound)
        XCTAssertEqual(frame.defectGuidedSensitivity, GrainMendSensitivity.guidedRange.upperBound)
        XCTAssertTrue(frame.defectMicroSpecks)
    }

    /// 검출기 민감도 상한은 두 모드 모두 1 이다.
    ///
    /// 가이드만 1.5 까지 올려 형태 게이트(면적/aspect/길이/두께)를 더 풀었더니, 그레인이 굵은
    /// 흑백 네거티브에서 텍스처가 통째로 한 덩어리 결함이 되어 ROI 를 뭉갰다(2026-07-26 실측).
    /// 그래서 1 로 되돌렸다 — 두 모드는 값을 따로 저장할 뿐 상한 계약은 같다.
    func testGuidedSensitivityCeilingMatchesAutomatic() {
        XCTAssertEqual(GrainMendSensitivity.automaticRange, 0.7...6.0)
        XCTAssertEqual(GrainMendSensitivity.guidedRange, 0.7...6.0)
        XCTAssertEqual(GrainMendSensitivity.guidedMaximumDetectorSensitivity, 1.0, accuracy: 1e-9)
        XCTAssertEqual(GrainMendSensitivity.detectorSensitivity(6.0, automatic: true), 1.0, accuracy: 1e-9)
        XCTAssertEqual(GrainMendSensitivity.detectorSensitivity(6.0, automatic: false), 1.0, accuracy: 1e-9)
        // 범위를 벗어난 저장값(1.5 시절의 9.0 포함)도 모드 상한을 넘지 않는다.
        XCTAssertEqual(GrainMendSensitivity.detectorSensitivity(99, automatic: true), 1.0, accuracy: 1e-9)
        XCTAssertEqual(GrainMendSensitivity.detectorSensitivity(9.0, automatic: false), 1.0, accuracy: 1e-9)
        XCTAssertEqual(GrainMendSensitivity.detectorSensitivity(0, automatic: false), 0, accuracy: 1e-9)
    }

    func testNoiseReductionToggleUsesDefaultStrengthAndCallsChange() {
        let frame = Self.makeFrame()
        var changeCount = 0
        let binding = DevelopInspectorBindings.noiseReductionEnabled(frame: frame) { changeCount += 1 }

        binding.wrappedValue = true

        XCTAssertEqual(frame.params.noiseReduction, 0.7)
        XCTAssertEqual(changeCount, 1)

        binding.wrappedValue = false

        XCTAssertEqual(frame.params.noiseReduction, 0)
        XCTAssertEqual(changeCount, 2)
    }

    func testManualBaseBindingClampsAndSwitchesToManualMode() {
        let frame = Self.makeFrame()
        var changeCount = 0
        var syncCount = 0
        let binding = DevelopInspectorBindings.manualBase(
            frame: frame,
            channel: 1,
            onChange: { changeCount += 1 },
            onSync: { syncCount += 1 }
        )

        binding.wrappedValue = 2

        XCTAssertEqual(frame.params.manualBaseRGB?.y, 1)
        XCTAssertEqual(frame.params.baseEstimationMode, .manual)
        XCTAssertEqual(changeCount, 1)
        XCTAssertEqual(syncCount, 1)
    }

    func testFilmStockNilReturnsBaseModeToAuto() {
        let frame = Self.makeFrame()
        frame.updateParams {
            $0.baseEstimationMode = .preset
            $0.filmStockDminID = "kodak-gold-200"
        }
        let binding = DevelopInspectorBindings.filmStockDminID(
            frame: frame,
            autoMatchScannerProfile: false,
            scannerProfiles: [],
            setModelScannerProfileID: { _ in },
            onChange: {},
            onSync: {}
        )

        binding.wrappedValue = nil

        XCTAssertNil(frame.params.filmStockDminID)
        XCTAssertEqual(frame.params.baseEstimationMode, .auto)
    }

    func testImportedFrameProcessCanChangeWithoutChangingScanFilmType() {
        let model = AppModel()
        model.scanFilmType = .colorPositive
        let frame = ScanFrame(
            scanIndex: 1,
            rawScanURL: URL(
                fileURLWithPath: "/tmp/negaflow-imported-process-\(UUID().uuidString).tiff"
            ),
            filmType: .colorNegative,
            sourceKind: .importedFile
        )

        model.applyDevelopmentProcess(.bwNegative, to: frame)

        XCTAssertEqual(frame.filmType, .bwNegative)
        XCTAssertEqual(frame.params.filmType, .bwNegative)
        XCTAssertEqual(model.filmType, .bwNegative)
        XCTAssertEqual(model.scanFilmType, .colorPositive)
    }

    func testAllFilmProcessesRenderAndUseTheirExpectedPolarity() async throws {
        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("negaflow-film-process-selection-\(UUID().uuidString).tiff")
        defer { try? FileManager.default.removeItem(at: sourceURL) }
        try MockScannerBackend.writeSyntheticNegative(width: 32, height: 20, to: sourceURL)
        let model = AppModel()
        let processes: [DevelopmentProcess] = [.c41, .e6, .d76, .bwReversal]
        var developedData: [DevelopmentProcess: Data] = [:]

        for (offset, process) in processes.enumerated() {
            let frame = ScanFrame(
                scanIndex: offset + 1,
                rawScanURL: sourceURL,
                filmType: .colorPositive,
                sourceKind: .importedFile
            )
            model.frames = [frame]

            model.applyDevelopmentProcess(process, to: frame)
            let deadline = Date().addingTimeInterval(10)
            // 정착 패스는 원본 미리보기를 별도 작업으로 미룬다(`renderDeferredRawPreview`).
            // 정착만 보고 넘어가면 바쁜 CI 에서 원본 미리보기가 아직 비어 있다.
            while (!frame.hasDevelopedOnce || !frame.developedIsSettled || frame.rawPreviewImage == nil),
                  Date() < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }

            XCTAssertEqual(frame.filmType, process.filmType)
            XCTAssertEqual(frame.params.filmType, process.filmType)
            XCTAssertEqual(frame.filmType.requiresInversion, process == .c41 || process == .d76)
            XCTAssertNil(frame.params.isDigitalSource)
            let raw = try XCTUnwrap(frame.rawPreviewImage?.tiffRepresentation)
            let developed = try XCTUnwrap(frame.developedImage?.tiffRepresentation)
            XCTAssertNotEqual(raw, developed)
            developedData[process] = developed
        }

        XCTAssertNotEqual(developedData[.c41], developedData[.e6])
        XCTAssertNotEqual(developedData[.d76], developedData[.bwReversal])
    }

    /// 프로세스 목록은 기존 필름 4종 뒤에 디지털 2종이 붙은 순서로 보인다.
    func testProcessListShowsDigitalEntriesBelowFilmProcesses() {
        XCTAssertEqual(DevelopmentProcess.allCases.map(\.displayName), [
            "C-41/ECN-2",
            "E-6",
            "D-76",
            "B&W Reversal",
            "Digital Color",
            "Digital B&W",
        ])
    }

    func testDigitalProcessKeepsPositivePipelineAndMarksParams() {
        let model = AppModel()
        let frame = Self.makeFrame()

        model.applyDevelopmentProcess(.digitalColor, to: frame)

        // 현상 경로는 E-6(colorPositive) 그대로이고 표시 이름만 달라진다.
        XCTAssertEqual(frame.filmType, .colorPositive)
        XCTAssertEqual(frame.params.filmType, .colorPositive)
        XCTAssertEqual(frame.params.isDigitalSource, true)
        XCTAssertEqual(model.activeDevelopmentProcess, .digitalColor)
        XCTAssertEqual(DevelopmentProcess.digitalColor.displayName, "Digital Color")

        model.applyDevelopmentProcess(.digitalBW, to: frame)

        XCTAssertEqual(frame.filmType, .bwPositive)
        XCTAssertEqual(frame.params.isDigitalSource, true)
        XCTAssertEqual(DevelopmentProcess.digitalBW.displayName, "Digital B&W")
    }

    /// 썸네일 아래 이름표는 디지털 사진을 슬라이드·흑백 포지티브로 부르지 않는다.
    func testThumbnailLabelNamesDigitalPhotosInEveryLanguage() {
        let expected: [AppLanguage: [String]] = [
            .english: ["Digital Color", "Digital B&W"],
            .korean: ["디지털 컬러", "디지털 흑백"],
            .japanese: ["デジタルカラー", "デジタルモノクロ"],
            .simplifiedChinese: ["数码彩色", "数码黑白"],
            .french: ["Couleur numérique", "N&B numérique"],
            .german: ["Digital Farbe", "Digital S/W"],
        ]
        let model = AppModel()
        let frame = Self.makeFrame()
        let label = FrameStripPresentationMode.developed
        for (language, names) in expected {
            for (process, name) in zip([DevelopmentProcess.digitalColor, .digitalBW], names) {
                model.applyDevelopmentProcess(process, to: frame)
                XCTAssertEqual(label.subtitle(for: frame, language: language), name)
            }
        }
        // 진짜 필름은 필름 종류 이름을 그대로 쓴다.
        model.applyDevelopmentProcess(.e6, to: frame)
        XCTAssertEqual(label.subtitle(for: frame, language: .korean), "슬라이드")
        model.applyDevelopmentProcess(.bwReversal, to: frame)
        XCTAssertEqual(label.subtitle(for: frame, language: .korean), "흑백 포지티브")
    }

    func testFilmProcessClearsDigitalMarkerInsteadOfStoringFalse() {
        let model = AppModel()
        let frame = Self.makeFrame()
        model.applyDevelopmentProcess(.digitalColor, to: frame)

        model.applyDevelopmentProcess(.e6, to: frame)

        XCTAssertEqual(frame.filmType, .colorPositive)
        // false가 아니라 nil이어야 기존 프레임과 인코딩이 같아진다.
        XCTAssertNil(frame.params.isDigitalSource)
        XCTAssertEqual(model.activeDevelopmentProcess, .e6)
        XCTAssertFalse(model.isDigitalSource)
    }

    /// 디지털 표시는 포지티브 경로에만 있다. 네거티브에 플래그가 남아도 필름으로 읽는다.
    func testDigitalMarkerOnNegativeFilmFallsBackToFilmProcess() {
        XCTAssertEqual(
            DevelopmentProcess(filmType: .colorNegative, isDigitalSource: true),
            .c41
        )
        XCTAssertEqual(
            DevelopmentProcess(filmType: .bwNegative, isDigitalSource: true),
            .d76
        )
        XCTAssertEqual(DevelopmentProcess(filmType: .colorPositive, isDigitalSource: nil), .e6)
    }

    /// 필름 프레임의 레시피 지문이 새 필드 때문에 바뀌면 기존 라이브러리가 전부 재현상/재내보내기
    /// 대상으로 오분류된다. 기본값에서는 키 자체가 인코딩되지 않아야 한다.
    func testDefaultParametersDoNotEncodeDigitalMarker() throws {
        let encoded = try JSONEncoder().encode(DevelopParameters())
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        XCTAssertNil(json["isDigitalSource"])

        var digital = DevelopParameters()
        digital.isDigitalSource = true
        let restored = try JSONDecoder().decode(
            DevelopParameters.self,
            from: try JSONEncoder().encode(digital)
        )
        XCTAssertEqual(restored.isDigitalSource, true)
    }

    private static func makeFrame() -> ScanFrame {
        ScanFrame(
            scanIndex: 1,
            rawScanURL: URL(fileURLWithPath: "/tmp/negaflow-bindings-test-\(UUID().uuidString).tiff"),
            filmType: .colorNegative
        )
    }
}
