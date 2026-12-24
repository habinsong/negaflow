import Chromabase
import Foundation

enum AgentPermission: String, CaseIterable, Sendable {
    /// 읽기만 한다.
    case readOnly = "read"
    /// 모든 변경을 확인한다.
    case confirmAll = "ask"
    /// 되돌릴 수 없는 일만 확인한다.
    case confirmRisky = "risky"
    /// 원본 파일이나 사진의 보정을 잃는 일만 확인한다.
    case automatic = "auto"
}

/// 대화의 한 차례가 바꾼 사진을 그 차례 전으로 되돌린다. 사진마다 처음 손대기 직전 값을 한 번만 적는다.
@MainActor
final class AgentTurnHistory {
    private struct PhotoState {
        let settings: DevelopSettingsSnapshot
        let pickState: FramePickState
        let rating: Int
        let defects: [DefectEditItem]
    }

    private struct Turn {
        let id: String
        var photos: [UUID: PhotoState] = [:]
    }

    private static let maximumTurnsPerConversation = 30

    private let model: AppModel
    private var turns: [String: [Turn]] = [:]
    private var permissions: [String: AgentPermission] = [:]
    private var active: Set<String> = []

    init(model: AppModel) { self.model = model }

    func permission(conversation: String?) -> AgentPermission {
        conversation.flatMap { permissions[$0] } ?? .confirmRisky
    }

    func begin(conversation: String, turn: String, permission: AgentPermission) {
        permissions[conversation] = permission
        active.insert(conversation)
        turns[conversation, default: []].append(Turn(id: turn))
        turns[conversation] = Array(turns[conversation]!.suffix(Self.maximumTurnsPerConversation))
    }

    func end(conversation: String) {
        active.remove(conversation)
        turns[conversation]?.removeAll { $0.photos.isEmpty }
    }

    func record(_ photos: [ScanFrame], conversation: String?) {
        guard let conversation, active.contains(conversation),
              let index = turns[conversation]?.indices.last else { return }
        for photo in photos where turns[conversation]![index].photos[photo.id] == nil {
            turns[conversation]![index].photos[photo.id] = PhotoState(
                settings: photo.developSettingsSnapshot,
                pickState: photo.pickState,
                rating: photo.rating,
                defects: photo.makeDefectEditUndoSnapshot()
            )
        }
    }

    func revertible(conversation: String) -> [String] {
        turns[conversation]?.filter { !$0.photos.isEmpty }.map(\.id) ?? []
    }

    /// 고른 차례와 그 뒤 차례를 함께 되돌린다. 뒤 차례의 값은 앞 차례 위에 쌓인 것이라 따로 남길 수 없다.
    func revert(conversation: String, turn: String) throws -> Int {
        guard let list = turns[conversation], let start = list.firstIndex(where: { $0.id == turn }) else {
            throw AgentToolError("nothing to revert")
        }
        var states: [UUID: PhotoState] = [:]
        for turn in list[start...] { states.merge(turn.photos) { first, _ in first } }
        let photos = model.frames.filter { states[$0.id] != nil && model.ownsFrame($0) }
        model.applyTransferredSettings(to: photos) { photo in
            guard let state = states[photo.id] else { return }
            photo.applyDevelopSettingsSnapshot(state.settings)
            photo.pickState = state.pickState
            photo.setRating(state.rating)
        }
        for photo in photos {
            guard let state = states[photo.id],
                  photo.defectEdits.map(\.id) != state.defects.map(\.id) else { continue }
            model.applyDefectHistorySnapshot(state.defects, to: photo, mode: .preservingInfrared)
        }
        model.developFramesAfterSettingsTransfer(photos)
        turns[conversation] = Array(list[..<start])
        return photos.count
    }
}
