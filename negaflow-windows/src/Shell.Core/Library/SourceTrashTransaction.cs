namespace Negaflow.Shell.Library;

public enum SourceTrashOutcome
{
    Committed,
    NothingToDo,
    MissingFiles,
    MoveFailed,
    CatalogCommitFailed,
}

/// <summary>휴지통으로 옮긴 한 건입니다. 되돌릴 때 씁니다.</summary>
/// <param name="OriginalRemains">휴지통에 든 것은 복사본이고 원본은 아직 제자리에 있습니다.</param>
public readonly record struct SourceTrashMove(string OriginalPath, string TrashedPath, bool OriginalRemains = false);

public sealed record SourceTrashResult(
    SourceTrashOutcome Outcome,
    IReadOnlyList<string> MissingPaths,
    string? FailedPath,
    IReadOnlyList<string> RollbackFailures)
{
    public bool IsSuccess => Outcome == SourceTrashOutcome.Committed;

    public static SourceTrashResult Committed => new(SourceTrashOutcome.Committed, [], null, []);
}

/// <summary>
/// 파일을 <b>OS 휴지통</b>으로 옮깁니다. macOS <c>SourceTrashTransaction</c> 과 같은 규칙입니다 —
/// 하나라도 실패하면 이미 옮긴 것을 역순으로 되돌려 반쯤 지운 상태를 남기지 않습니다.
/// </summary>
/// <remarks>
/// 네트워크와 이동식 드라이브에는 휴지통이 없습니다. 그곳의 파일은 이 컴퓨터로 복사해 내용을 맞춰 본 뒤
/// 그 복사본을 휴지통에 넣고, 원본은 맨 나중에 지웁니다.
/// </remarks>
public static class SourceTrashTransaction
{
    /// <summary>존재를 확인하고 휴지통으로 옮깁니다. 카탈로그는 그 뒤에 지웁니다.</summary>
    public static SourceTrashResult Stage(
        IReadOnlyList<string> paths,
        out IReadOnlyList<SourceTrashMove> staged)
    {
        ArgumentNullException.ThrowIfNull(paths);
        staged = [];

        string[] unique = [.. paths
            .Where(path => !string.IsNullOrWhiteSpace(path))
            .Distinct(StringComparer.OrdinalIgnoreCase)];
        if (unique.Length == 0)
        {
            return new SourceTrashResult(SourceTrashOutcome.NothingToDo, [], null, []);
        }

        string[] missing = [.. unique.Where(path => !File.Exists(path))];
        if (missing.Length > 0)
        {
            return new SourceTrashResult(SourceTrashOutcome.MissingFiles, missing, null, []);
        }

        using LocalCopies copies = new();
        // 휴지통에 넣을 파일 → 원래 자리.
        Dictionary<string, string> origins = new(StringComparer.OrdinalIgnoreCase);
        foreach (string path in unique)
        {
            if ((RecycleBin.Covers(path) ? path : copies.Add(path)) is not { } local || !RecycleBin.Fits(local))
            {
                return new SourceTrashResult(SourceTrashOutcome.MoveFailed, [], path, []);
            }
            origins[local] = path;
        }

        SourceTrashMove[] moved = [.. RecycleBin.Move([.. origins.Keys]).Select(move =>
        {
            string origin = origins.GetValueOrDefault(move.OriginalPath, move.OriginalPath);
            return new SourceTrashMove(
                origin, move.TrashedPath, !string.Equals(origin, move.OriginalPath, StringComparison.OrdinalIgnoreCase));
        })];
        string? failed = unique.FirstOrDefault(path =>
            !moved.Any(move => string.Equals(move.OriginalPath, path, StringComparison.OrdinalIgnoreCase)));
        for (int index = 0; index < moved.Length && failed is null; ++index)
        {
            if (moved[index].OriginalRemains)
            {
                moved[index] = moved[index] with { OriginalRemains = !TryDelete(moved[index].OriginalPath) };
                failed = moved[index].OriginalRemains ? moved[index].OriginalPath : null;
            }
        }
        if (failed is not null)
        {
            return new SourceTrashResult(SourceTrashOutcome.MoveFailed, [], failed, Rollback(moved));
        }
        staged = moved;
        return SourceTrashResult.Committed;
    }

    private static bool TryDelete(string path)
    {
        try
        {
            File.Delete(path);
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    /// <summary>휴지통에서 제자리로 되돌립니다. 마지막 것부터 돌립니다.</summary>
    public static IReadOnlyList<string> Rollback(IReadOnlyList<SourceTrashMove> staged)
    {
        ArgumentNullException.ThrowIfNull(staged);
        List<string> failures = [];
        for (int index = staged.Count - 1; index >= 0; --index)
        {
            SourceTrashMove move = staged[index];
            try
            {
                if (move.OriginalRemains)
                {
                    RecycleBin.Discard(move);
                }
                else
                {
                    RecycleBin.Restore(move);
                }
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException
                or NotSupportedException or ArgumentException or PathTooLongException)
            {
                failures.Add(move.OriginalPath);
            }
        }
        return failures;
    }
}
