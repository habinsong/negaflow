import Chromabase
import Foundation

/// 모델이 쓰기 쉬운 짧은 조건을 라이브러리 검색 조건으로 옮긴다.
@MainActor
struct AgentLibraryFilter {
    private static let names: Set<String> = Set(LibraryTextField.allCases.filter { $0 != .anySearchable }.map(\.rawValue))
        .union([
            "text", "rating_min", "rating_max", "flag", "film_type", "export_state", "edit_state", "source",
            "virtual_copy", "infrared", "defects", "conditions", "match",
        ])

    let photos: AgentPhotoIndex

    func query(_ arguments: AgentArguments) throws -> LibraryQuery {
        let filter = AgentArguments(arguments["filter"])
        // 모르는 조건을 버리면 모델은 걸러진 목록이라고 믿는다.
        if let unknown = filter.fields.keys.sorted().first(where: { !Self.names.contains($0) }) {
            throw AgentToolError("unknown filter \(unknown); use \(Self.names.sorted().joined(separator: ", "))")
        }
        var conditions: [LibraryQueryCondition] = []
        let phrase = (arguments.optionalString("text") ?? filter.optionalString("text")).map(Self.withoutWildcards)
        if let text = phrase, !text.isEmpty {
            conditions.append(.text(LibraryTextCondition(field: .anySearchable, rule: .containsPhrase, value: text)))
        }
        for field in LibraryTextField.allCases where field != .anySearchable {
            let phrases = filter.strings(field.rawValue).map(Self.withoutWildcards).filter { !$0.isEmpty }
            guard let first = phrases.first else { continue }
            conditions.append(phrases.count == 1
                ? .text(LibraryTextCondition(field: field, rule: .containsPhrase, value: first))
                : .textIsAnyOf(field: field, values: phrases + values(of: field, containing: phrases)))
        }
        if let minimum = try filter.int("rating_min", in: 0...5) {
            conditions.append(.rating(comparison: .greaterThanOrEqual, value: minimum))
        }
        if let maximum = try filter.int("rating_max", in: 0...5) {
            conditions.append(.rating(comparison: .lessThanOrEqual, value: maximum))
        }
        let flags = try values(filter, "flag", as: FramePickState.self)
        if !flags.isEmpty { conditions.append(.pickState(isAnyOf: flags)) }
        let films = try values(filter, "film_type", as: FilmType.self)
        if !films.isEmpty { conditions.append(.filmType(isAnyOf: films)) }
        let exports = try values(filter, "export_state", as: LibraryExportState.self)
        if !exports.isEmpty { conditions.append(.exportState(isAnyOf: exports)) }
        let edits = try values(filter, "edit_state", as: LibraryUserEditState.self)
        if !edits.isEmpty { conditions.append(.userEditState(isAnyOf: edits)) }
        let sources = try values(filter, "source", as: LibrarySourceAvailability.self)
        if !sources.isEmpty { conditions.append(.sourceAvailability(isAnyOf: sources)) }
        if let value = filter.bool("virtual_copy") { conditions.append(.virtualCopy(value)) }
        if let value = filter.bool("infrared") { conditions.append(.infraredCapture(value)) }
        if let value = filter.bool("defects") { conditions.append(.defectRecipe(value)) }
        // 짧은 조건으로 못 쓰는 검색은 저장 형식 그대로 받는다.
        for raw in filter["conditions"]?.arrayValue ?? [] {
            do { conditions.append(try raw.decoded(as: LibraryQueryCondition.self)) } catch {
                throw AgentToolError("filter.conditions has an invalid entry: \(raw.text)")
            }
        }
        return LibraryQuery(matchMode: filter.optionalString("match") == "any" ? .any : .all, conditions: conditions)
    }

    /// 앱의 "여러 값 중 하나"는 값 전체가 같아야 한다. 부분 일치가 되게 라이브러리에 있는 값으로 푼다.
    private func values(of field: LibraryTextField, containing phrases: [String]) -> [String] {
        let predicates = phrases.map {
            LibraryPreparedTextPredicate(LibraryTextCondition(field: field, rule: .containsPhrase, value: $0))
        }
        let known = Set(photos.model.makeLibraryQueryContext().factsByFrameID.values.flatMap { $0.textValues[field] ?? [] })
        return known.filter { value in
            predicates.contains { $0.matches([value], knowledgeIsComplete: true) }
        }.sorted()
    }

    /// 모델은 부분 일치에도 `*이름*` 을 자주 쓴다. 글자 그대로 찾으면 늘 0장이 나온다.
    private static func withoutWildcards(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "*").union(.whitespaces))
    }

    private func values<Value: RawRepresentable & CaseIterable>(
        _ filter: AgentArguments, _ key: String, as type: Value.Type
    ) throws -> [Value] where Value.RawValue == String {
        try filter.strings(key).map { text in
            guard let value = Value(rawValue: text) else {
                throw AgentToolError("filter.\(key) must be one of \(Value.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return value
        }
    }
}
