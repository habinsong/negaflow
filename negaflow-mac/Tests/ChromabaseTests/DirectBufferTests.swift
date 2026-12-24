import XCTest
@testable import Chromabase

final class DirectBufferTests: XCTestCase {
    func testBuffersOnBothSidesOfTheThresholdAreWritableAndReleasable() throws {
        for byteCount in [16, DirectBuffer.minimumMappedBytes - 1, DirectBuffer.minimumMappedBytes,
                          3 * DirectBuffer.minimumMappedBytes + 1] {
            let pointer = try XCTUnwrap(DirectBuffer.allocate(byteCount))
            memset(pointer, 0xA5, byteCount)
            XCTAssertEqual(pointer.load(fromByteOffset: byteCount - 1, as: UInt8.self), 0xA5)
            DirectBuffer.deallocate(pointer, byteCount: byteCount)
        }
    }
}
