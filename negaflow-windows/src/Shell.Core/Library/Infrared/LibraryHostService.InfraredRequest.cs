using Negaflow.Catalog;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell;

public sealed partial class LibraryHostService
{
    /// <summary>
    /// 사진 하나의 IR 정리를 지금 돌리고 끝날 때까지 기다립니다. 예약된 자동 정리와 같은 상태 표시를 씁니다.
    /// </summary>
    internal async Task<InfraredDefectApplyStatus> CleanInfraredAsync(string frameId)
    {
        if (document is not { } open ||
            Frames.FirstOrDefault(frame => string.Equals(frame.Id, frameId, StringComparison.Ordinal)) is not
                { InfraredPath: { } infraredPath } frame ||
            !DefectSourceIdentityReader.TryRead(frame.SourcePath, out DefectSourceIdentity identity))
        {
            return InfraredDefectApplyStatus.InvalidFrame;
        }
        _ = infraredClean.YieldToManualTool(frameId);
        BeginScannerInfraredClean(frameId);
        InfraredDefectApplyResult result = await InfraredDefectRecipeCoordinator.RunFilesAsync(
            open, frame, identity, frame.SourcePath, infraredPath);
        CompleteScannerInfraredClean(frameId, result);
        return result.Status;
    }
}
