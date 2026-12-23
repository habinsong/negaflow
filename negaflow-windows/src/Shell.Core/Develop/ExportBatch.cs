using Negaflow.Catalog;
using Negaflow.Interop;

namespace Negaflow.Shell.Develop;

public enum ExportBatchItemState
{
    Queued,
    Running,
    Succeeded,
    Failed,
    Cancelled,
}

/// <summary>한 장이 어디로 어떤 설정으로 나갈지입니다. 계획은 실행 전에 전부 세웁니다.</summary>
/// <param name="Snapshot">
/// 계획을 세운 순간의 사진입니다. 도는 동안 사진을 고쳐도 이 값으로 나가므로 한 묶음 안에 고치기
/// 전과 뒤의 그림이 섞이지 않습니다.
/// </param>
public sealed record ExportBatchPlan(
    LibraryFrameSnapshot Snapshot,
    ExportSettings Settings,
    string DestinationPath)
{
    public string FrameId => Snapshot.Id;

    public string SourcePath => Snapshot.SourcePath;

    public DevelopExportFormat Format => Settings.Format;

    /// <summary>실패 목록에서 어느 출력인지 가려내는 이름입니다.</summary>
    public string Label => LibraryFrameNaming.DisplayName(Snapshot);
}

/// <param name="Outcome">
/// 현상까지 간 결과입니다. 실패했는데 비어 있으면 목적지 폴더를 만들지 못한 것입니다.
/// </param>
public sealed record ExportBatchItem(
    ExportBatchPlan Plan,
    ExportBatchItemState State,
    DevelopExportOutcome? Outcome = null);

public sealed record ExportBatchSummary(
    int Total,
    int Succeeded,
    int Failed,
    int Cancelled)
{
    public bool IsSuccess => Total > 0 && Succeeded == Total;
}

/// <summary>
/// 고른 여러 장을 차례로 내보냅니다. macOS 의 배치와 같은 규칙입니다 — 계획을 먼저 전부 세워
/// 같은 경로가 두 번 나오지 않게 하고, 한 장이 실패해도 나머지를 계속 내보내며, 무엇이 어떤
/// 이유로 실패했는지 항목마다 남깁니다.
/// </summary>
/// <remarks>
/// <para>
/// 동시에 <see cref="DevelopExportCoordinator.MaximumConcurrentExports"/> 장을 돌립니다 —
/// macOS <c>startExportBatch(… maximumConcurrent: 2)</c> 와 같은 수입니다.
/// </para>
/// <para>
/// 앞 판 주석은 "현상 한 장이 이미 모든 코어를 쓰므로 동시에 돌려도 전체 시간은 그대로" 라고
/// 적어 두었는데, 실측이 그렇지 않았습니다. frame_1(5088×3401) 한 장을 내보내는 동안 CPU 는
/// 5,109ms 를 쓰고 벽시계는 1,960ms 였습니다 — 16 코어에서 병렬도 2.6 입니다. 103MB 를
/// 디스크에 쓰는 구간에서는 CPU 가 통째로 놉니다. 그 자리를 두 번째 장이 씁니다.
/// </para>
/// </remarks>
public sealed class ExportBatchCoordinator
{
    private readonly LibraryHostService library;

    public ExportBatchCoordinator(LibraryHostService library)
    {
        ArgumentNullException.ThrowIfNull(library);
        this.library = library;
    }

    public event EventHandler<ExportBatchItem>? ItemChanged;

    public bool IsRunning { get; private set; }

    /// <summary>한 장 안에서의 진행도입니다. 여러 장을 돌릴 때는 장수로 셉니다.</summary>
    public Action<double>? FrameProgress { get; init; }

    /// <summary>
    /// 고른 frame 들을 계획으로 바꿉니다. 파일명이 겹치면 macOS 처럼 뒤에 번호를 붙여 갈라 놓고,
    /// 이미 있는 파일도 덮지 않습니다 — 내보내기가 이전 결과를 지우면 되돌릴 수 없습니다.
    /// </summary>
    public static IReadOnlyList<ExportBatchPlan> Plan(
        IReadOnlyList<LibraryFrameSnapshot> frames,
        ExportSettings settings,
        Func<LibraryFrameSnapshot, LibraryRollSnapshot?>? rollFor = null)
    {
        ArgumentNullException.ThrowIfNull(frames);
        ArgumentNullException.ThrowIfNull(settings);
        ExportSettings normalized = settings.Normalize();
        ExportDestination destination = normalized.Destination;
        var taken = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var plans = new List<ExportBatchPlan>(frames.Count);
        // 날짜는 배치 한 번에 하나입니다. frame 마다 지금을 물으면 자정을 넘긴 배치가 두 날짜로
        // 갈립니다.
        DateTimeOffset exportedAt = DateTimeOffset.Now;
        for (int index = 0; index < frames.Count; ++index)
        {
            LibraryFrameSnapshot frame = frames[index];
            if (frame.IsPreviewScan) { continue; }
            string path = destination.PathFor(
                frame.SourcePath,
                ExportNamingContexts.For(
                    frame,
                    rollFor?.Invoke(frame),
                    normalized.SequenceStart + index,
                    exportedAt));
            plans.Add(new ExportBatchPlan(
                frame,
                normalized,
                Unique(path, taken, normalized, frame.SourcePath)));
        }
        return plans;
    }

    /// <summary>실패한 출력만 다시 냅니다. 그사이 생긴 파일을 덮지 않도록 이름만 새로 찾습니다.</summary>
    public static IReadOnlyList<ExportBatchPlan> Replan(IReadOnlyList<ExportBatchPlan> failed)
    {
        ArgumentNullException.ThrowIfNull(failed);
        var taken = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        return
        [
            .. failed.Select(plan => plan with
            {
                DestinationPath = Unique(
                    plan.DestinationPath, taken, plan.Settings, plan.SourcePath),
            }),
        ];
    }

    /// <summary>
    /// 목적지 폴더가 없으면 만듭니다. macOS 도 내보낼 때 폴더를 만듭니다. 느린 네트워크 드라이브가
    /// 있으므로 워커에서 부릅니다.
    /// </summary>
    public static bool TryCreateFolder(string destinationPath)
    {
        try
        {
            if (Path.GetDirectoryName(destinationPath) is { Length: > 0 } folder)
            {
                _ = Directory.CreateDirectory(folder);
            }
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or
            ArgumentException or NotSupportedException)
        {
            return false;
        }
    }

    /// <summary>
    /// 이미 있는 파일을 덮지 않도록 빈 이름을 찾습니다.
    /// </summary>
    /// <remarks>
    /// <b>한 장 내보내기도 이것을 씁니다.</b> 앞 판은 배치만 이 자리를 지나고 한 장은
    /// <c>ExportDestination.PathFor</c> 를 그대로 썼습니다. 엔진은 이미 있는 파일을 덮지
    /// 않으므로(`atomic_output_file.cpp`: <c>destination_exists</c>), 같은 사진을 두 번째로
    /// 내보내면 <b>언제나</b> 실패했습니다 — 화면에는 "Develop stopped at writing the file:
    /// destination_exists" 만 떴고, 사용자가 할 수 있는 일이 없었습니다.
    /// </remarks>
    public static string UniquePath(string path, ExportSettings? settings = null, string? sourcePath = null) =>
        Unique(path, [], settings, sourcePath);

    private static IEnumerable<string> ArtifactPaths(string path, ExportSettings? settings, string? sourcePath)
    {
        yield return path;
        if (settings?.WriteSidecar == true)
        {
            yield return ExportArtifactPairing.SidecarPath(path);
            yield return ExportArtifactPairing.XmpPath(path);
        }
        if (settings?.WriteMainFlatMaster == true) { yield return ExportFlatMaster.PathFor(path); }
        if (settings?.WriteOriginalRaw == true && sourcePath is not null)
        { yield return ExportArtifactPairing.OriginalPath(path, sourcePath); }
    }

    private static string Unique(string path, HashSet<string> taken, ExportSettings? settings, string? sourcePath)
    {
        string directory = Path.GetDirectoryName(path) ?? string.Empty;
        string stem = Path.GetFileNameWithoutExtension(path);
        string extension = Path.GetExtension(path);
        string candidate = path;
        for (int suffix = 2; ArtifactPaths(candidate, settings, sourcePath).Any(item => taken.Contains(item) || Path.Exists(item)); ++suffix)
        {
            candidate = Path.Combine(directory, $"{stem}-{suffix}{extension}");
        }
        foreach (string item in ArtifactPaths(candidate, settings, sourcePath)) { taken.Add(item); }
        return candidate;
    }

    /// <summary>
    /// 계획마다 인코딩이 다를 수 있습니다. 섞어 고른 묶음에서 PRINT 사진만 프린터 프로파일을
    /// 받아야 합니다 — macOS 도 계획마다 따로 정합니다.
    /// </summary>
    public async Task<ExportBatchSummary> RunAsync(
        IReadOnlyList<ExportBatchPlan> plans,
        Func<ExportBatchPlan, ExportEncodingOptions> encodingFor,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(plans);
        ArgumentNullException.ThrowIfNull(encodingFor);
        if (IsRunning || plans.Count == 0)
        {
            return new ExportBatchSummary(plans.Count, 0, 0, plans.Count);
        }

        IsRunning = true;
        int succeeded = 0;
        int failed = 0;
        int cancelled = 0;
        // 큐가 닫히면(창이 사라지는 중) 남은 장을 시작하지 않습니다. 워커가 여럿이므로
        // `break` 대신 공유 표시를 씁니다 — 모두 UI 스레드에서 돌아 잠금이 필요 없습니다.
        bool queueClosed = false;
        int slots = Math.Min(plans.Count, DevelopExportCoordinator.MaximumConcurrentExports);
        try
        {
            await ExportBatchScheduler.RunAsync(
                plans,
                slots,
                async plan =>
                {
                    if (queueClosed)
                    {
                        return;
                    }
                    if (cancellationToken.IsCancellationRequested)
                    {
                        ++cancelled;
                        Report(plan, ExportBatchItemState.Cancelled);
                        return;
                    }
                    Report(plan, ExportBatchItemState.Running);
                    if (!await Task.Run(() => TryCreateFolder(plan.DestinationPath))
                            .ConfigureAwait(true))
                    {
                        ++failed;
                        Report(plan, ExportBatchItemState.Failed);
                        return;
                    }
                    DevelopExportOutcome? outcome = null;
                    bool delivered = await library.ExportAsync(
                        plan.Snapshot,
                        plan.DestinationPath,
                        plan.Format,
                        completed => outcome = completed,
                        encodingFor(plan),
                        slots,
                        FrameProgress).ConfigureAwait(true);
                    if (!delivered)
                    {
                        ++cancelled;
                        queueClosed = true;
                        return;
                    }
                    if (outcome is
                        { Kind: DevelopExportOutcomeKind.Completed, Result.Succeeded: true })
                    {
                        ++succeeded;
                        Report(plan, ExportBatchItemState.Succeeded, outcome);
                    }
                    else
                    {
                        ++failed;
                        Report(plan, ExportBatchItemState.Failed, outcome);
                    }
                }).ConfigureAwait(true);
        }
        finally
        {
            IsRunning = false;
        }
        return new ExportBatchSummary(plans.Count, succeeded, failed, cancelled);
    }

    private void Report(
        ExportBatchPlan plan,
        ExportBatchItemState state,
        DevelopExportOutcome? outcome = null) =>
        ItemChanged?.Invoke(this, new ExportBatchItem(plan, state, outcome));
}
