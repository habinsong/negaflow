import Foundation

/// 모델에게 그대로 돌려줄 수 있는 실패 이유. 무엇을 고쳐 다시 부르면 되는지 적는다.
struct AgentToolError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

struct AgentImage: Sendable {
    let jpeg: Data
}

struct AgentReply: Sendable {
    var body: AgentJSON
    var images: [AgentImage] = []

    init(_ body: AgentJSON = ["ok": true], images: [AgentImage] = []) {
        self.body = body
        self.images = images
    }
}

/// 도구 인자. 없는 값·틀린 형식을 모델이 고칠 수 있는 말로 알린다.
struct AgentArguments: Sendable {
    let fields: [String: AgentJSON]

    init(_ value: AgentJSON?) { fields = value?.objectValue ?? [:] }

    subscript(key: String) -> AgentJSON? {
        guard let value = fields[key], value != .null else { return nil }
        return value
    }

    func string(_ key: String) throws -> String {
        guard let value = optionalString(key) else { throw AgentToolError("\(key) is required") }
        return value
    }

    func optionalString(_ key: String) -> String? {
        guard let text = self[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    func strings(_ key: String) -> [String] {
        if let single = self[key]?.stringValue { return [single] }
        return self[key]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    func bool(_ key: String) -> Bool? { self[key]?.boolValue }

    func double(_ key: String, in range: ClosedRange<Double>? = nil) throws -> Double? {
        guard let value = self[key] else { return nil }
        guard let number = value.doubleValue, number.isFinite else { throw AgentToolError("\(key) must be a number") }
        if let range, !range.contains(number) {
            throw AgentToolError("\(key) must be between \(range.lowerBound) and \(range.upperBound)")
        }
        return number
    }

    func int(_ key: String, in range: ClosedRange<Int>? = nil) throws -> Int? {
        guard let number = try double(key) else { return nil }
        guard let integer = Int(exactly: number.rounded()) else { throw AgentToolError("\(key) must be an integer") }
        if let range, !range.contains(integer) {
            throw AgentToolError("\(key) must be between \(range.lowerBound) and \(range.upperBound)")
        }
        return integer
    }

    func value<Value: RawRepresentable & CaseIterable>(
        _ key: String, as type: Value.Type
    ) throws -> Value? where Value.RawValue == String {
        try value(key, among: Array(Value.allCases))
    }

    func value<Value: RawRepresentable>(
        _ key: String, among choices: [Value]
    ) throws -> Value? where Value.RawValue == String {
        guard let text = optionalString(key) else { return nil }
        guard let value = choices.first(where: { $0.rawValue == text }) else {
            throw AgentToolError("\(key) must be one of \(choices.map(\.rawValue).joined(separator: ", "))")
        }
        return value
    }

    func point(_ key: String) throws -> CGPoint? {
        guard let value = self[key] else { return nil }
        return try Self.point(value, name: key)
    }

    static func point(_ value: AgentJSON, name: String) throws -> CGPoint {
        guard let numbers = value.arrayValue?.compactMap(\.doubleValue), numbers.count == 2,
              numbers.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            throw AgentToolError("\(name) must be [x, y] with both values between 0 and 1")
        }
        return CGPoint(x: numbers[0], y: numbers[1])
    }

    func rect(_ key: String) throws -> CGRect? {
        guard let value = self[key] else { return nil }
        guard let numbers = value.arrayValue?.compactMap(\.doubleValue), numbers.count == 4,
              numbers.allSatisfy({ $0.isFinite && (0...1).contains($0) }), numbers[2] > 0, numbers[3] > 0,
              numbers[0] + numbers[2] <= 1.0001, numbers[1] + numbers[3] <= 1.0001 else {
            throw AgentToolError("\(key) must be [x, y, width, height] inside 0…1")
        }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}

/// 도구 하나를 부른 대화. 되돌리기와 권한이 대화마다 다르다.
struct AgentCallContext: Sendable {
    var conversation: String?
}
