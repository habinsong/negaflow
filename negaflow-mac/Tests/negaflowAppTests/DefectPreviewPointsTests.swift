import Chromabase
import CoreGraphics
import XCTest
@testable import negaflowApp

/// 결함 기록의 점과 마스크를 빨리 읽는 경로는 `PropertyListDecoder`·`BoundedZlibDecoder` 와 같은 값을
/// 내야 하고, 모양이 다르면 맡지 않아야 한다.
final class DefectPreviewPointsTests: XCTestCase {
    func testPreparedPointsMatchThePlainDecoder() throws {
        // 항목과 컴포넌트마다 점 개수와 값이 달라, 자리가 하나라도 밀리면 드러난다.
        let sidecar = document(items: [item(components: 3, seed: 1), item(components: 0, seed: 2), item(components: 5, seed: 3)])
        for format in [PropertyListSerialization.PropertyListFormat.binary, .xml] {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = format
            let data = try encoder.encode(sidecar)
            let prepared = PropertyListDecoder()
            prepared.userInfo[DefectPreviewPoints.userInfoKey] = try XCTUnwrap(DefectPreviewPoints(propertyList: data))
            XCTAssertEqual(try prepared.decode(DefectSidecarV2.self, from: data).items, sidecar.items)
            XCTAssertEqual(try PropertyListDecoder().decode(DefectSidecarV2.self, from: data).items, sidecar.items)
        }
    }

    func testUnexpectedPointShapeIsLeftToThePlainDecoder() throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let text = try XCTUnwrap(String(data: encoder.encode(document(items: [item(components: 1, seed: 1)])), encoding: .utf8))
        let broken = Data(text.replacingOccurrences(of: "<real>", with: "<string>")
            .replacingOccurrences(of: "</real>", with: "</string>").utf8)
        XCTAssertNil(DefectPreviewPoints(propertyList: broken))
        XCTAssertNil(DefectPreviewPoints(propertyList: Data("bplist".utf8)))
        XCTAssertThrowsError(try PropertyListDecoder().decode(DefectSidecarV2.self, from: broken))
    }

    func testDecodeExactlyAcceptsOnlyTheStatedLength() throws {
        let raw = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 7) })
        let packed = try (raw as NSData).compressed(using: .zlib) as Data
        XCTAssertEqual(BoundedZlibDecoder.decodeExactly(packed, byteCount: raw.count), raw)
        XCTAssertNil(BoundedZlibDecoder.decodeExactly(packed, byteCount: raw.count - 1))
        XCTAssertNil(BoundedZlibDecoder.decodeExactly(packed, byteCount: raw.count + 1))
        XCTAssertNil(BoundedZlibDecoder.decodeExactly(packed.prefix(packed.count / 2), byteCount: raw.count))
        XCTAssertNil(BoundedZlibDecoder.decodeExactly(Data(), byteCount: raw.count))
        XCTAssertNil(BoundedZlibDecoder.decodeExactly(packed, byteCount: 0))
    }

    private func document(items: [DefectEditItemRecord]) -> DefectSidecarV2 {
        let source = UUID()
        let snapshot = try! DefectRecipeSnapshot(frameID: source, revision: 1, sourceIdentity: nil, items: items)
        return DefectSidecarV2(snapshot: snapshot)
    }

    private func item(components: Int, seed: Int) -> DefectEditItemRecord {
        DefectEditItemRecord(
            id: UUID(), kind: .brush, enabled: true, strength: 1, label: .brush(strokeCount: 1),
            summaryKind: .brush, baseSize: CGSize(width: 640, height: 480),
            preview: (0..<components).map { component in
                DefectPreviewComponentRecord(
                    classification: DefectClass.allCases[(component + seed) % DefectClass.allCases.count],
                    confidence: Double(component) / 7,
                    points: (0..<(component * 3 + seed)).map {
                        CGPoint(x: Double($0 * seed) / 13, y: $0 == 0 ? 0 : Double(component - $0) / 3)
                    }
                )
            },
            strokes: [DefectStrokeRecord(points: [CGPoint(x: 0.25, y: 0.5)], thickness: 4)]
        )
    }
}
