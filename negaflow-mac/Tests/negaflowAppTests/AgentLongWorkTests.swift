import AppKit
import Chromabase
import Foundation
import ScannerKit
import XCTest
@testable import negaflowApp

/// 오래 걸리는 일(스캔·일괄 현상·먼지 제거·인화)의 진행을 도구가 사실대로 말하는지 본다.
@MainActor
final class AgentLongWorkTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var model: AppModel!
    private var router: AgentToolRouter!
    private let backend = FailingScannerBackend()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-long-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "negaflow-agent-long-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        let disks = DiskStorageStore(defaults: defaults)
        disks.locationMode = .custom
        disks.rootPath = root.appendingPathComponent("storage").path
        disks.scansPath = root.appendingPathComponent("storage/Scans").path
        disks.scanPreviewsPath = root.appendingPathComponent("storage/Previews").path
        disks.exportPath = root.appendingPathComponent("storage/Exports").path
        disks.quickExportPath = root.appendingPathComponent("storage/Quick").path
        model = AppModel(
            exportSettingsStore: ExportSettingsStore(defaults: defaults),
            printWorkspaceSettingsStore: PrintWorkspaceSettingsStore(defaults: defaults),
            diskStorageStore: disks,
            scannerDemoBackend: backend,
            libraryCatalogURL: root.appendingPathComponent("library.json"),
            libraryDefectDirectoryURL: root.appendingPathComponent("defects"),
            libraryBackupDirectoryURL: root.appendingPathComponent("backups")
        )
        await model.restoreLibraryOnLaunch()
        router = AgentToolRouter(model: model)
    }

    override func tearDown() async throws {
        router = nil
        model = nil
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    private func reply(_ name: String, _ arguments: AgentJSON) async throws -> AgentReply {
        try await XCTUnwrap(router.tool(named: name)).run(AgentArguments(arguments))
    }

    private func body(_ name: String, _ arguments: AgentJSON) async throws -> AgentJSON {
        try await reply(name, arguments).body
    }

    private func addFrames(_ count: Int, infrared: Bool = false) throws -> AgentJSON {
        let frames = try (1...count).map { index in
            let source = root.appendingPathComponent("source-\(index).tif")
            try MockScannerBackend.writeSyntheticNegative(width: 48, height: 32, to: source)
            return ScanFrame(
                scanIndex: index, rawScanURL: source, filmType: .colorNegative,
                infraredScanURL: infrared ? source : nil,
                sourcePixelWidth: 48, sourcePixelHeight: 32,
                sourceMetadata: SourceMetadataReader.read(from: source)
            )
        }
        model.frames = frames
        XCTAssertTrue(model.assignNewPersistentFrames(frames))
        return .array(frames.map { .string(AgentPhotoIndex.reference($0.id)) })
    }

    private func reference(_ frame: ScanFrame) -> AgentJSON { .string(AgentPhotoIndex.reference(frame.id)) }

    // MARK: 일괄 현상

    /// 아직 시작하지 않은 사진도 그리는 중으로 세고, 보기는 다 그려진 뒤에 답한다.
    func testQueuedPhotosCountAsDevelopingAndAreViewedAfterRendering() async throws {
        let photos = try addFrames(18)
        model.developFramesAfterSettingsTransfer(model.frames)
        let job = try await body("job", ["kind": "develop"])
        XCTAssertEqual(job["running"], true, job.text)
        XCTAssertEqual(job["developing"], 18, job.text)

        let sheet = try await reply("photo_view", ["photos": photos])
        XCTAssertEqual(sheet.images.count, 2)
        let listed = try XCTUnwrap(sheet.body["photos"]?.arrayValue)
        XCTAssertEqual(AgentJSON.array(listed.compactMap { $0["id"] }), photos)
        XCTAssertEqual(listed.compactMap { $0["n"]?.doubleValue }, (1...18).map(Double.init))
        XCTAssertTrue(listed.allSatisfy { $0["rendering"] == nil && $0["luma_5_50_95"]?.arrayValue?.count == 3 }, sheet.body.text)
        XCTAssertTrue(model.frames.allSatisfy(\.hasDevelopedOnce))
        XCTAssertTrue(model.queuedDevelopmentFrameIDs.isEmpty)
    }

    func testWaitingReportsHowFarTheWorkIs() async throws {
        let photos = try addFrames(6)
        let develop = try XCTUnwrap(router.tool(named: "develop_set") as? any AgentReportingTool)
        var reports: [AgentJSON] = []
        let arguments: AgentJSON = ["photos": photos, "same": ["set": ["exposure": 0.5]]]
        let reply = try await develop.run(AgentArguments(arguments)) { reports.append($0) }
        XCTAssertEqual(reply.images.count, 1)
        XCTAssertEqual(reports.first, ["tool": "develop_set", "done": 0, "total": 6])
        XCTAssertTrue(reports.dropLast().allSatisfy { $0["total"] == 6 }, "\(reports.map(\.text))")
        XCTAssertEqual(reports.last, [:])
    }

    /// 먼지를 찾는 동안에는 결과가 비어 있어도 끝난 것이 아니다. 내보내기는 그 뒤에 시작한다.
    func testExportWaitsForInfraredCleaning() async throws {
        let photos = try addFrames(1)
        let frame = model.frames[0]
        await AgentRendering(model: model).settle(frame)
        let session = model.beginInfraredCleanSession(for: frame)
        let job = try await body("job", ["kind": "scan"])
        XCTAssertEqual(job["infrared_cleaning"], 1, job.text)
        XCTAssertEqual(job["running"], true, job.text)

        let started = try await body("export", ["action": "quick_export", "photos": photos, "quick_settings": ["format": "jpeg"]])
        XCTAssertEqual(started["developing_first"], 1, started.text)
        XCTAssertNil(started["total"])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(model.exportBatchStore.isRunning)

        model.completeInfraredClean(
            .failure(.noDefects), to: frame, session: session,
            frameLifecycleRevision: frame.defectDetectRevision, taskWasCancelled: false
        )
        let finished = try await body("job", ["kind": "export", "wait_seconds": 30])
        XCTAssertEqual(finished["export"]?["files"]?.arrayValue?.count, 1, finished.text)
    }

    func testInfraredActionWaitsAndReportsTheResult() async throws {
        let photos = try addFrames(1, infrared: true)
        let frame = model.frames[0]
        frame.infraredAutoCleanAttempted = true
        await AgentRendering(model: model).settle(frame)
        func finish(with failure: InfraredDefectRemoval.Failure) -> Task<Void, Never> {
            let session = model.beginInfraredCleanSession(for: frame)
            let revision = frame.defectDetectRevision
            return Task { [model] in
                try? await Task.sleep(for: .milliseconds(300))
                _ = model!.completeInfraredClean(
                    .failure(failure), to: frame, session: session,
                    frameLifecycleRevision: revision, taskWasCancelled: false
                )
            }
        }
        let clean = finish(with: .noDefects)
        let started = ContinuousClock.now
        _ = try await body("grainmend", ["action": "infrared", "photos": photos])
        await clean.value
        XCTAssertGreaterThan(ContinuousClock.now - started, .milliseconds(250))
        let broken = finish(with: .coverageTooHigh(0.5))
        do {
            _ = try await body("grainmend", ["action": "infrared", "photos": photos])
            XCTFail("a failed cleaning was reported as done")
        } catch let error as AgentToolError {
            XCTAssertTrue(error.message.contains("infrared cleaning failed"), error.message)
        }
        await broken.value
    }

    func testARefusedRequestChangesNothing() async throws {
        let photos = try addFrames(2)
        let export = model.exportDPI, quick = model.quickExportDPI
        let refused: [(String, AgentJSON)] = [
            ("transform", ["photos": photos, "rotate": 90, "perspective": ["vertical": 9_999]]),
            ("develop_set", ["photos": photos, "same": ["set": ["exposure": 0.5]], "input_gamma": 99]),
            ("export", ["action": "settings", "settings": ["dpi": 123, "jpeg_quality": 5]]),
            ("export", ["action": "settings", "settings": ["dpi": 123], "quick_settings": ["dpi": 123, "long_edge": -1]]),
            ("library_edit", ["action": "create_roll", "name": "A", "photos": ["zzzz9999"]]),
        ]
        for (tool, arguments) in refused {
            do {
                _ = try await body(tool, arguments)
                XCTFail("\(tool) \(arguments.text)")
            } catch is AgentToolError {}
        }
        _ = try await body("develop_action", ["action": "save_snapshot", "photos": [reference(model.frames[0])], "name": "A"])
        _ = try await body("develop_set", ["photos": photos, "same": ["set": ["contrast": 0.2]]])
        do {
            _ = try await body("develop_action", ["action": "apply_snapshot", "photos": photos, "name": "A"])
            XCTFail("the second photo has no snapshot")
        } catch is AgentToolError {}
        XCTAssertTrue(model.frames.allSatisfy { $0.imageTransform == .identity && $0.params.exposure == 0 })
        XCTAssertTrue(model.frames.allSatisfy { $0.params.contrast == 0.2 })
        XCTAssertEqual([model.exportDPI, model.quickExportDPI], [export, quick])
        XCTAssertTrue(model.rolls.allSatisfy { $0.name != "A" })
    }

    func testAViewRightAfterRotatingShowsTheRotatedPhoto() async throws {
        let photos = try addFrames(1)
        let frame = model.frames[0]
        await AgentRendering(model: model).settle(frame)
        frame.cachedDevelopedBase = nil
        let sheet = try await reply("transform", ["photos": photos, "rotate": 90])
        let image = try XCTUnwrap(NSImage(data: XCTUnwrap(sheet.images.first).jpeg))
        XCTAssertGreaterThan(image.size.height, image.size.width)
    }

    // MARK: 스캔

    private func preview() async throws -> Int {
        model.demoMode = true
        model.selectedDeviceID = MockScannerBackend.flatbedScannerID
        await model.loadCapabilities()
        model.statusMessage = "앞선 일의 문구"
        let started = try await body("scan", ["action": "preview"])
        XCTAssertEqual(started["scanning"], true, started.text)
        XCTAssertNotNil(started["status_bar"])
        XCTAssertNotEqual(started["status_bar"], "앞선 일의 문구")
        _ = try await body("job", ["kind": "scan", "wait_seconds": 60])
        return model.flatbedScanRegions.count
    }

    /// 새 사진은 이번 스캔의 것만이다. 앞 롤과 그 뒤에 만든 사본이 섞이지 않는다.
    func testNewPhotosAreOnlyThisScan() async throws {
        let count = try await preview()
        XCTAssertGreaterThan(count, 1)
        _ = try await body("scan", ["action": "scan"])
        let first = try await body("job", ["kind": "scan", "wait_seconds": 60])
        XCTAssertEqual(first["scan"]?["new_photos"]?.arrayValue?.count, count, first.text)
        XCTAssertNil(first["scan"]?["missing"])
        XCTAssertNil(first["scan"]?["error"])
        let spoiled = try XCTUnwrap(model.frames.last { !$0.isPreviewScan })
        spoiled.infraredCleanFailure = "너무 많음"
        let failed = try await body("job", ["kind": "scan"])["scan"]?["dust_failed"]
        XCTAssertEqual(failed, .object([AgentPhotoIndex.reference(spoiled.id): "너무 많음"]))
        let old = Set(model.frames.map(\.id))

        _ = try await preview()
        let previewed = try await body("job", ["kind": "scan"])
        XCTAssertNil(previewed["scan"]?["new_photos"], "프리뷰는 새 사진을 만들지 않는다")

        _ = try await body("scan", ["action": "scan"])
        _ = try await body("job", ["kind": "scan", "wait_seconds": 60])
        let fresh = model.frames.filter { !old.contains($0.id) }
        _ = try await body("library_edit", ["action": "virtual_copy", "photos": [reference(fresh[0])]])
        let second = try await body("job", ["kind": "scan"])
        XCTAssertEqual(second["scan"]?["new_photos"], .array(fresh.map(reference)), second.text)
    }

    func testStoppedBatchReportsWhatIsMissingAndWhy() async throws {
        let count = try await preview()
        backend.failAfter(2)
        _ = try await body("scan", ["action": "scan"])
        let job = try await body("job", ["kind": "scan", "wait_seconds": 60])
        XCTAssertEqual(job["scan"]?["new_photos"]?.arrayValue?.count, 2, job.text)
        XCTAssertEqual(job["scan"]?["missing"], AgentJSON(count - 2), job.text)
        XCTAssertTrue(job["scan"]?["error"]?.stringValue?.contains("paper jam") == true, job.text)
        // 남은 프레임만 다시 뜰 수 있게 실패한 자리만 남는다.
        XCTAssertEqual(model.flatbedScanRegions.count, count - 2)
    }

    // MARK: 인화와 버전

    /// 메모리에 두는 제거본보다 많은 사진을 한 판에 담는다. 앞 사진의 것은 디스크로 밀려나 있다.
    func testContactSheetWithMoreCleanedPhotosThanMemoryKeeps() async throws {
        let photos = try addFrames(model.maxResidentCleanedRaw + 3)
        for frame in model.frames {
            model.appendDefectEdit(DefectEditItem(
                edit: .brush([DefectStroke(points: [CGPoint(x: 0.5, y: 0.5)], thickness: 0.06)]),
                label: .brush(strokeCount: 1),
                summaryKind: .classBreakdown(DefectClassBreakdown(counts: [], meanConfidence: 0)),
                preview: [], baseSize: nil
            ), to: frame)
        }
        _ = try await body("job", ["kind": "develop", "wait_seconds": 30])
        _ = try await body("print", ["action": "settings", "set": ["layout": "contactSheet"]])
        _ = try await body("export", ["action": "settings", "quick_settings": ["format": "jpeg", "dpi": 72]])
        _ = try await body("print", ["action": "quick_export", "photos": photos])
        let job = try await body("job", ["kind": "export", "wait_seconds": 60])
        XCTAssertNil(job["export"]?["error"], job.text)
        XCTAssertEqual(job["export"]?["files"]?.arrayValue?.count, 1, job.text)
    }

    /// 내보내기 dpi 는 9600까지 고를 수 있지만 판은 600까지다. Windows 앱처럼 가까운 값으로 만든다.
    func testSheetResolutionIsLimited() {
        let store = model.printWorkspaceSettingsStore
        XCTAssertEqual([0, 30, 300, 1_200].map { store.compositionSettings(dpi: $0).dpi }, [300, 72, 300, 600])
    }

    func testSnapshotKeepsItsName() async throws {
        let photos = try addFrames(1)
        _ = try await body("develop_action", ["action": "save_snapshot", "photos": photos, "name": "밝게"])
        XCTAssertEqual(model.frames[0].developSnapshots.map(\.name), ["밝게"])
        _ = try await body("develop_action", ["action": "apply_snapshot", "photos": photos, "name": "밝게"])
    }
}

/// 정한 장수까지만 뜨는 스캐너.
private final class FailingScannerBackend: ScannerBackend, @unchecked Sendable {
    private let mock = MockScannerBackend()
    private let lock = NSLock()
    private var remaining: Int?

    func failAfter(_ count: Int) { lock.withLock { remaining = count } }

    var backendType: BackendType { mock.backendType }
    func detectScanners() async throws -> [ScannerDescriptor] { try await mock.detectScanners() }
    func getCapabilities(scannerID: String) async throws -> ScannerCapabilities {
        try await mock.getCapabilities(scannerID: scannerID)
    }
    func startPreviewScan(
        _ options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> ScanResult { try await mock.startPreviewScan(options, progress: progress) }
    func startFullScan(
        _ options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> ScanResult {
        let fails = lock.withLock { () -> Bool in
            guard let left = remaining else { return false }
            remaining = left - 1
            return left <= 0
        }
        if fails { throw ScannerError(.ioFailure, "paper jam") }
        return try await mock.startFullScan(options, progress: progress)
    }
    func cancelScan() async { await mock.cancelScan() }
    func getLastError() -> ScannerError? { mock.getLastError() }
}
