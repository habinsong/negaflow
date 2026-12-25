using Negaflow.Catalog;

namespace Negaflow.Shell.Library;

/// <summary>
/// 원본 파일을 휴지통으로 옮기고 카탈로그에서도 지웁니다. macOS
/// <c>performSourceDeletion</c> 과 같은 차례입니다.
/// </summary>
/// <remarks>
/// <para>
/// 파일을 먼저 휴지통으로 옮기고, 그다음 카탈로그에서 프레임을 지웁니다. 카탈로그가 실패하면
/// 파일을 제자리로 되돌립니다.
/// </para>
/// <para>
/// 파일 삭제는 되돌릴 수 없는 수명주기입니다 — macOS 도 이 뒤로는 카탈로그 undo 기록을
/// 무효로 만듭니다. Windows 도 같은 이유로 되돌리기를 걸지 않습니다.
/// </para>
/// </remarks>
public static class SourceDeletionCoordinator
{
    /// <remarks>네트워크의 원본은 복사하는 데 오래 걸리므로 파일 일은 화면 스레드 밖에서 합니다.</remarks>
    public static async Task<SourceTrashResult> RunAsync(LibraryHostService library, SourceDeletionPlan plan)
    {
        ArgumentNullException.ThrowIfNull(library);
        ArgumentNullException.ThrowIfNull(plan);

        // 계획을 세운 뒤 목록이 바뀌었을 수 있습니다. 지금도 그 프레임들이 있는지 봅니다.
        HashSet<string> live = new(
            library.Frames.Select(frame => frame.Id),
            StringComparer.Ordinal);
        string[] frameIds = [.. plan.Groups
            .SelectMany(group => group.FrameIds)
            .Distinct(StringComparer.Ordinal)
            .Where(live.Contains)];
        if (frameIds.Length == 0)
        {
            return new SourceTrashResult(SourceTrashOutcome.NothingToDo, [], null, []);
        }

        (SourceTrashResult staged, IReadOnlyList<SourceTrashMove> moves) = await Task.Run(() =>
            (SourceTrashTransaction.Stage(plan.AllPaths, out IReadOnlyList<SourceTrashMove> done), done));
        if (!staged.IsSuccess)
        {
            return staged;
        }

        // 되돌릴 수 있는 "제거" 와 달리 썸네일 캐시도 같이 버립니다.
        if (library.RemoveFrames(frameIds, sourceFilesRemoved: true) == 0)
        {
            IReadOnlyList<string> rollback = await Task.Run(() => SourceTrashTransaction.Rollback(moves));
            return new SourceTrashResult(
                SourceTrashOutcome.CatalogCommitFailed, [], null, rollback);
        }

        return SourceTrashResult.Committed;
    }
}
