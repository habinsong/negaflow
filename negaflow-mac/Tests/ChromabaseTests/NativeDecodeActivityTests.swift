import Foundation
import os
import XCTest
@testable import Chromabase

/// 앱을 끝내기 전에 도는 RAW 디코드를 취소하고 라이브러리에서 나올 때까지 기다린다.
final class NativeDecodeActivityTests: XCTestCase {
    func testCloseCancelsRunningDecodesAndWaitsForThem() throws {
        let activity = NativeDecodeActivity()
        let cancelled = DispatchSemaphore(value: 0)
        let ended = OSAllocatedUnfairLock(initialState: false)
        let ticket = try XCTUnwrap(activity.begin(cancel: { cancelled.signal() }))
        DispatchQueue.global().async {
            cancelled.wait()
            Thread.sleep(forTimeInterval: 0.05)
            ended.withLock { $0 = true }
            activity.end(ticket)
        }

        XCTAssertTrue(activity.close(timeout: 10))
        XCTAssertTrue(ended.withLock { $0 }, "디코드가 끝나기 전에 돌아오면 안 된다")
        XCTAssertNil(activity.begin(cancel: {}), "끝내는 중에는 새 디코드를 시작하지 않는다")
    }

    func testCloseGivesUpAfterTheTimeout() throws {
        let activity = NativeDecodeActivity()
        _ = try XCTUnwrap(activity.begin(cancel: {}))
        XCTAssertFalse(activity.close(timeout: 0.02))
    }
}
