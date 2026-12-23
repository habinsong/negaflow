import AppKit
import ScannerKit
import XCTest
@testable import negaflowApp

/// 넘기던 방향의 다음 사진을 미리 준비해 고르는 순간 바로 보여 주는 경로.
@MainActor
final class NeighborPreviewPreparationTests: XCTestCase {
    private var directory: URL!
    private var model: AppModel!
    private var frames: [ScanFrame] = []

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neighbor-preview-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        model = AppModel(
            libraryCatalogURL: directory.appendingPathComponent("catalog.sqlite"),
            libraryDefectDirectoryURL: directory.appendingPathComponent("defects"),
            libraryBackupDirectoryURL: directory.appendingPathComponent("backups"))
        frames = try (1...3).map { index in
            let url = directory.appendingPathComponent("source\(index).tiff")
            try MockScannerBackend.writeSyntheticNegative(width: 240, height: 160, to: url)
            let frame = ScanFrame(scanIndex: index, rawScanURL: url,
                                  filmType: .colorPositive, sourceKind: .importedFile)
            // 가져오기가 하는 것과 같은 초기 상태.
            frame.updateParams { $0.filmType = .colorPositive }
            frame.thumbnailImage = NSImage(size: NSSize(width: 8, height: 8))
            return frame
        }
        model.frames = frames
        model.canvasDisplayTargetPixels = 512
        model.activeWorkspaceModule = .develop
    }

    override func tearDown() async throws {
        await model.neighborCameraRAWPrefetchTask?.value
        await model.selectedFrameDevelopTask?.value
        try? FileManager.default.removeItem(at: directory)
        model = nil
        frames = []
    }

    private func select(_ frame: ScanFrame) {
        model.selectFrame(frame, orderedFrameIDs: frames.map(\.id), modifiers: [])
    }

    private func settle() async {
        await model.selectedFrameDevelopTask?.value
        await model.neighborCameraRAWPrefetchTask?.value
    }

    func testPreparationFollowsTheBrowsingDirectionAndTurnsBackAtTheEnd() async {
        select(frames[0])
        XCTAssertTrue(model.neighborToPrepare(for: frames[0]) === frames[1])
        select(frames[2])
        XCTAssertTrue(model.neighborToPrepare(for: frames[2]) === frames[1], "끝에서는 되돌아갈 쪽을 준비한다")
        select(frames[1])
        XCTAssertTrue(model.neighborToPrepare(for: frames[1]) === frames[0], "거꾸로 넘기면 앞쪽을 준비한다")
        await settle()
    }

    func testSelectingAPreparedNeighborShowsItsFirstImageInTheSameUpdate() async throws {
        select(frames[0])
        await settle()
        XCTAssertEqual(model.neighborRenderHead?.frameID, frames[1].id)
        XCTAssertNil(frames[1].developedImage, "고르기 전에는 화면 상태를 바꾸지 않는다")

        select(frames[1])
        XCTAssertNotNil(frames[1].developedImage)
        XCTAssertFalse(frames[1].developedIsSettled, "첫 화면은 정착 결과가 아니다")
        await settle()
        XCTAssertTrue(frames[1].developedIsSettled)
        XCTAssertNil(model.presentedFirstImage)
        XCTAssertEqual(model.neighborRenderHead?.frameID, frames[2].id, "다음 사진 준비가 이어진다")
    }

    func testPreparedFirstImageIsTheOneTheLoopWouldRender() async throws {
        select(frames[0])
        await settle()
        let snapshot = model.interactiveSnapshot(for: frames[1], baseKey: model.filmBaseCacheKey(for: frames[1]))
        let prepared = try XCTUnwrap(model.neighborRenderHead?.finishedOutput(for: snapshot))
        let direct = try DevelopFrameRenderer.render(snapshot)
        XCTAssertEqual(prepared.result.developed.dataProvider?.data, direct.developed.dataProvider?.data)
    }

    func testAnEditAfterPreparationDiscardsThePreparedImage() async throws {
        select(frames[0])
        await settle()
        frames[1].updateParams { $0.exposure = 0.8 }

        select(frames[1])
        XCTAssertNil(frames[1].developedImage, "예전 값으로 그린 그림을 올리지 않는다")
        await settle()
        XCTAssertTrue(frames[1].developedIsSettled)
        XCTAssertEqual(frames[1].developedImage?.size, frames[0].developedImage?.size)
    }

    func testNeighborWithDefectEditsGetsItsCleanedRawWithoutTouchingTheRecipe() async throws {
        let recipe = try bindDefectEdit(to: frames[1])
        select(frames[0])
        await settle()

        XCTAssertNotNil(frames[1].identityMatchedCleanedRawImage)
        XCTAssertEqual(frames[1].defectRecipeIdentity, recipe)
        XCTAssertNil(frames[1].cleanRawTask)
        XCTAssertFalse(frames[1].isRemovingDefects)
        XCTAssertNil(frames[1].developedImage)

        select(frames[1])
        XCTAssertNotNil(frames[1].developedImage)
        XCTAssertEqual(frames[1].displayedCleanRawRevision, frames[1].cleanRawRevision,
                       "먼지를 지운 그림이라야 바로 올릴 수 있다")
        await settle()
        XCTAssertTrue(frames[1].developedIsSettled)
    }

    func testMovingAwayStopsAPreparationButADevelopRequestTakesItOver() async throws {
        _ = try bindDefectEdit(to: frames[1])
        model.rebuildCleanedRaw(frames[1], quiet: true, preparesOnly: true)
        let abandoned = try XCTUnwrap(frames[1].cleanRawTask)
        model.cancelPreparedCleanedRawBuild(frames[1])
        await abandoned.value
        XCTAssertNil(frames[1].cleanedRawImage)
        XCTAssertNil(frames[1].cleanRawTask)

        model.rebuildCleanedRaw(frames[1], quiet: true, preparesOnly: true)
        let build = try XCTUnwrap(frames[1].cleanRawTask)
        await model.developFrame(frames[1])
        XCTAssertFalse(frames[1].cleanRawBuildPreparesOnly)
        await build.value
        XCTAssertNotNil(frames[1].cleanedRawImage)
        XCTAssertNotNil(frames[1].developedImage, "기다리던 현상 요청이 사라지면 빈 화면이 남는다")
    }

    private func bindDefectEdit(to frame: ScanFrame) throws -> DefectRecipeIdentity {
        let edit = DefectEditItem(
            edit: .brush([DefectStroke(points: [CGPoint(x: 0.4, y: 0.5)], thickness: 0.05)]),
            label: .brush(strokeCount: 1),
            summaryKind: .classBreakdown(DefectClassBreakdown(counts: [], meanConfidence: 0)),
            preview: [], baseSize: nil)
        frame.defectEdits = [edit]
        let snapshot = try DefectRecipeSnapshot(
            frameID: frame.id, revision: 1,
            sourceIdentity: try AppModel.defectSourceIdentity(for: frame.rawScanURL),
            items: [DefectEditItemRecord(item: edit)])
        model.installDefectRecipeIdentity(snapshot.identity, on: frame)
        return snapshot.identity
    }
}
