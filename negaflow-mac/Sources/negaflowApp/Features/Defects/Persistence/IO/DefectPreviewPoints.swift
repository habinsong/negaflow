import Chromabase
import CoreGraphics
import Foundation

/// 결함 기록의 검출 미리보기 점을 한 번에 읽어 둔 것.
///
/// 적외선 기록은 점을 장당 수만 개 담는다. `PropertyListDecoder` 는 점마다 컨테이너를 새로 만들어
/// 기록 읽기의 대부분을 여기에 썼다(중간값 28ms, 최대 145ms). 같은 파일을 `PropertyListSerialization`
/// 으로 읽으면 중간값 3ms 다. 파일 형식과 읽은 값은 그대로다.
final class DefectPreviewPoints: Sendable {
    static let userInfoKey = CodingUserInfoKey(rawValue: "negaflow.defectPreviewPoints")!

    /// [항목][컴포넌트] 순서의 점.
    private let points: [[[CGPoint]]]

    /// 모양이 하나라도 예상과 다르면 nil. 그때는 `PropertyListDecoder` 가 원래대로 읽고 판정한다.
    init?(propertyList data: Data) {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary,
              let items = root["items"] as? NSArray else { return nil }
        var points: [[[CGPoint]]] = []
        points.reserveCapacity(items.count)
        for item in items {
            guard let preview = (item as? NSDictionary)?["preview"] as? NSArray else { return nil }
            var components: [[CGPoint]] = []
            components.reserveCapacity(preview.count)
            for component in preview {
                guard let pairs = (component as? NSDictionary)?["points"] as? NSArray,
                      let decoded = Self.points(pairs) else { return nil }
                components.append(decoded)
            }
            points.append(components)
        }
        self.points = points
    }

    /// `items/항목/preview/컴포넌트` 위치의 점. 위치가 어긋나면 nil.
    func points(at codingPath: [CodingKey]) -> [CGPoint]? {
        guard codingPath.count == 4, codingPath[0].stringValue == "items", codingPath[2].stringValue == "preview",
              let item = codingPath[1].intValue, let component = codingPath[3].intValue,
              points.indices.contains(item), points[item].indices.contains(component) else { return nil }
        return points[item][component]
    }

    private static func points(_ pairs: NSArray) -> [CGPoint]? {
        var decoded: [CGPoint] = []
        decoded.reserveCapacity(pairs.count)
        for pair in pairs {
            guard let pair = pair as? NSArray, pair.count == 2,
                  let x = pair[0] as? NSNumber, let y = pair[1] as? NSNumber else { return nil }
            decoded.append(CGPoint(x: x.doubleValue, y: y.doubleValue))
        }
        return decoded
    }
}

extension DefectPreviewComponentRecord {
    private enum Key: String, CodingKey {
        case classification
        case confidence
        case points
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        let prepared = (decoder.userInfo[DefectPreviewPoints.userInfoKey] as? DefectPreviewPoints)?
            .points(at: decoder.codingPath)
        self.init(
            classification: try container.decode(DefectClass.self, forKey: .classification),
            confidence: try container.decode(Double.self, forKey: .confidence),
            points: try prepared ?? container.decode([CGPoint].self, forKey: .points)
        )
    }
}
