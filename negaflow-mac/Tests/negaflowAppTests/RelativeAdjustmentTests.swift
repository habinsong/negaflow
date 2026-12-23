import XCTest
@testable import Chromabase
import ScannerKit
@testable import negaflowApp

@MainActor
final class RelativeAdjustmentTests: XCTestCase {
    func testOneDragKeepsDifferencesAndUndoesInOneStep() {
        let (model, frames) = makeModel(exposures: [-0.35, 0.0, 1.27, 0.4], selected: 3)
        defer { model.frames = [] }
        let before = frames.map(\.params)
        let start = Date()

        for (step, value) in [-0.05, -0.12, -0.2].enumerated() {
            model.adjustSelection(
                of: frames[1], .exposure, to: value, now: start.addingTimeInterval(Double(step) * 0.1)
            )
        }

        XCTAssertEqual(frames.map(\.params.exposure), [-0.55, -0.2, 1.07, 0.4])
        XCTAssertEqual(frames.map(\.params.density), [0.11, 0.11, 0.11, 0.11])

        model.performUndo()
        XCTAssertEqual(frames.map(\.params), before)
        model.performRedo()
        XCTAssertEqual(frames.map(\.params.exposure), [-0.55, -0.2, 1.07, 0.4])
    }

    /// 끄는 도중 끝에 닿았다 돌아오면 차이도 돌아와야 한다. 손을 뗀 뒤에는 새 조작이다.
    func testTouchingTheLimitDuringADragDoesNotLoseTheDifferences() {
        let (model, frames) = makeModel(exposures: [4.8, 0.0], selected: 2)
        defer { model.frames = [] }
        let start = Date()

        model.adjustSelection(of: frames[1], .exposure, to: 1.0, now: start)
        XCTAssertEqual(frames.map(\.params.exposure), [5.0, 1.0])
        model.adjustSelection(of: frames[1], .exposure, to: 0.1, now: start.addingTimeInterval(0.2))
        XCTAssertEqual(frames.map(\.params.exposure), [4.9, 0.1])

        let next = start.addingTimeInterval(5)
        model.adjustSelection(of: frames[1], .exposure, to: 0.2, now: next)
        XCTAssertEqual(frames.map(\.params.exposure), [5.0, 0.2])
        model.performUndo()
        XCTAssertEqual(frames.map(\.params.exposure), [4.9, 0.1])
        model.performUndo()
        XCTAssertEqual(frames.map(\.params.exposure), [4.8, 0.0])
    }

    /// 끌던 중에 되돌리면 되돌린 값에서 다시 시작해야 한다.
    func testUndoDuringTheDragWindowStartsAnotherDrag() {
        let (model, frames) = makeModel(exposures: [-0.3, 0.2], selected: 2)
        defer { model.frames = [] }
        let start = Date()
        model.adjustSelection(of: frames[0], .exposure, to: 0.7, now: start)
        model.performUndo()
        model.adjustSelection(of: frames[0], .exposure, to: -0.2, now: start.addingTimeInterval(0.1))
        XCTAssertEqual(frames.map(\.params.exposure), [-0.2, 0.3])
        model.performUndo()
        XCTAssertEqual(frames.map(\.params.exposure), [-0.3, 0.2])
    }

    func testEachAdjustmentChangesOnlyItsOwnValue() {
        for adjustment in RelativeAdjustment.allCases {
            let (model, frames) = makeModel(exposures: [0.0, 0.5], selected: 2)
            defer { model.frames = [] }
            var expected = frames.map(\.params)
            for index in expected.indices { expected[index][keyPath: adjustment.keyPath] += 0.25 }
            let value = frames[0].params[keyPath: adjustment.keyPath] + 0.25
            model.adjustSelection(of: frames[0], adjustment, to: value)
            XCTAssertEqual(frames.map(\.params), expected, "\(adjustment)")
        }
    }

    /// 끄는 동안 여러 번 불려도 나머지 사진은 한 번만 현상하고, 끊긴 묶음의 사진이 빠지지 않아야 한다.
    func testRapidAdjustmentsDevelopEachPhotoOnce() async {
        let frames = (1...3).map(makeFrame(index:))
        let queue = RelativeAdjustmentDevelopQueue()
        var batches: [[UUID]] = []
        let done = expectation(description: "develop batch")
        let develop: ([ScanFrame]) -> Task<Void, Never>? = { batch in
            batches.append(batch.map(\.id))
            done.fulfill()
            return nil
        }
        queue.schedule([frames[0], frames[1]], after: .milliseconds(20), develop: develop)
        queue.schedule([frames[1], frames[2]], after: .milliseconds(20), develop: develop)
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(batches, [frames.map(\.id)])
    }

    private func makeModel(exposures: [Double], selected: Int) -> (AppModel, [ScanFrame]) {
        let model = AppModel()
        let frames = exposures.enumerated().map { index, exposure in
            let frame = makeFrame(index: index + 1)
            frame.updateParams { $0.exposure = exposure; $0.density = 0.11 }
            return frame
        }
        model.frames = frames
        model.selectedFrameID = frames[0].id
        model.selectedFrameIDs = Set(frames.prefix(selected).map(\.id))
        // 화면에서는 조작마다 서로 다른 이벤트다. 시험은 한 이벤트 안에서 돈다.
        model.catalogUndoManager?.groupsByEvent = false
        return (model, frames)
    }

    private func makeFrame(index: Int) -> ScanFrame {
        ScanFrame(
            scanIndex: index,
            rawScanURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("relative-adjustment-\(UUID().uuidString).tif"),
            filmType: .colorNegative
        )
    }
}
