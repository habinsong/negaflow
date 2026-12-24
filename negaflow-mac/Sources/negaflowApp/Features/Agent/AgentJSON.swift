import Foundation

/// 에이전트 플러그인과 주고받는 JSON 값. 설정 모델(현상·내보내기·인화)이 모두 Codable 이라, 받은
/// 값을 지금 값 위에 겹친 뒤 원래 타입으로 다시 읽어 검증한다.
enum AgentJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AgentJSON])
    case object([String: AgentJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([AgentJSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: AgentJSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // 정수는 정수로 쓴다. 1.0 과 1 이 섞이면 같은 상태가 다른 글자가 되어 캐시가 깨진다.
            if let integer = Int64(exactly: value) { try container.encode(integer) }
            else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// 키를 정렬해 쓴다. 같은 상태는 항상 같은 글자다.
    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(self)) ?? Data("null".utf8), as: UTF8.self)
    }

    subscript(key: String) -> AgentJSON? {
        guard case .object(let fields) = self else { return nil }
        return fields[key]
    }

    var stringValue: String? { if case .string(let value) = self { return value } else { return nil } }
    var doubleValue: Double? { if case .number(let value) = self { return value } else { return nil } }
    var boolValue: Bool? { if case .bool(let value) = self { return value } else { return nil } }
    var arrayValue: [AgentJSON]? { if case .array(let value) = self { return value } else { return nil } }
    var objectValue: [String: AgentJSON]? { if case .object(let value) = self { return value } else { return nil } }

    static func encoding(_ value: some Encodable) throws -> AgentJSON {
        try JSONDecoder().decode(AgentJSON.self, from: JSONEncoder().encode(value))
    }

    func decoded<Value: Decodable>(as type: Value.Type) throws -> Value {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }

    /// 객체는 키마다 겹치고 나머지는 통째로 바꾼다. `null` 은 그 키를 지워 기본값으로 되돌린다.
    func merging(_ change: AgentJSON) -> AgentJSON {
        guard case .object(var fields) = self, case .object(let changes) = change else { return change }
        for (key, value) in changes {
            if value == .null { fields[key] = nil }
            else { fields[key] = fields[key]?.merging(value) ?? value }
        }
        return .object(fields)
    }

    /// `base` 와 다른 값만 남긴다. 같으면 nil.
    func difference(from base: AgentJSON) -> AgentJSON? {
        guard self != base else { return nil }
        guard case .object(let fields) = self, case .object(let baseFields) = base else { return self }
        var changed: [String: AgentJSON] = [:]
        for (key, value) in fields {
            guard let original = baseFields[key] else {
                changed[key] = value
                continue
            }
            if let difference = value.difference(from: original) { changed[key] = difference }
        }
        return changed.isEmpty ? nil : .object(changed)
    }

    /// 소수 넷째 자리까지만 쓴다. 토큰만 늘리는 자릿수를 뺀다.
    var rounded: AgentJSON {
        switch self {
        case .number(let value): .number((value * 10_000).rounded() / 10_000)
        case .array(let values): .array(values.map(\.rounded))
        case .object(let fields): .object(fields.mapValues(\.rounded))
        default: self
        }
    }
}

extension AgentJSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(arrayLiteral elements: AgentJSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, AgentJSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    init(_ value: Int) { self = .number(Double(value)) }
    init(_ value: String?) { self = value.map(AgentJSON.string) ?? .null }
}

extension AgentJSON {
    /// 값이 있는 칸만 담는다.
    static func compact(_ fields: [String: AgentJSON?]) -> AgentJSON {
        .object(fields.compactMapValues { value in
            guard let value, value != .null else { return nil }
            return value
        })
    }
}
