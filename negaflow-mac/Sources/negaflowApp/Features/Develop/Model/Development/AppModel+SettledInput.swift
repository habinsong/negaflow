import Chromabase
import Foundation

extension AppModel {
    /// 정착 렌더가 원본을 풀어야 하면 그 디코드만 먼저 돌린다. 결과는 원래 정착 패스와 같은 함수로 만든다.
    func awaitSettledInput(
        for frame: ScanFrame, snapshot: DevelopFrameSnapshot
    ) async -> SettledInputPreparation.Outcome {
        guard snapshot.preloadedPreviewRaw == nil, snapshot.preloadedRaw == nil,
              !snapshot.isInputGammaPreview, snapshot.inputGammaPreviewSource == nil else { return .unavailable }
        let preparation: SettledInputPreparation
        if let current = frame.settledInputPreparation, current.key == settledInputKey(for: frame) {
            preparation = current
        } else {
            preparation = beginSettledInputPreparation(for: frame) {
                try? DevelopFrameRenderer.settledPreviewInput(snapshot)
            }
        }
        let outcome = await preparation.wait()
        if case .superseded = outcome { return outcome }
        if frame.settledInputPreparation === preparation { frame.settledInputPreparation = nil }
        return outcome
    }

    @discardableResult
    func beginSettledInputPreparation(
        for frame: ScanFrame, produce: @escaping @Sendable () async -> DevelopFramePreviewRaw?
    ) -> SettledInputPreparation {
        frame.settledInputPreparation?.cancel()
        let key = settledInputKey(for: frame)
        let preparation = SettledInputPreparation(key: key, produce: produce) { [weak self, weak frame] input in
            guard let self, let frame, self.ownsFrame(frame), self.settledInputKey(for: frame) == key else { return }
            self.applyPreviewRawCache(input, to: frame, maxDimension: DevelopFrameRenderer.fullMaxDimension)
            // 첫 화면 입력으로 잰 값은 여기까지다. 다음 끌기는 정착 입력에서 다시 줄인다.
            frame.provisionalPreviewInput = nil
            self.markDevelopedResident(frame)
        }
        frame.settledInputPreparation = preparation
        return preparation
    }

    func settledInputKey(for frame: ScanFrame) -> SettledInputPreparation.Key {
        SettledInputPreparation.Key(
            sourceURL: frame.rawScanURL, cleanedURL: frame.identityMatchedCleanedRawDiskURL,
            sourceRevision: frame.sourceLocationRevision, cleanRawRevision: frame.cleanRawRevision)
    }

    /// 새 편집이 들어왔다. 옛 값의 정착은 어차피 버려지므로 멈추고, 원본 디코드는 계속 둔다.
    func supersedeSettledDevelop(_ frame: ScanFrame) {
        if let preparation = frame.settledInputPreparation, preparation.isAwaited {
            preparation.supersede()
        } else if cachedSettledPreviewRaw(for: frame) != nil {
            frame.cancelSettledDevelopRender?()
        }
    }
}
