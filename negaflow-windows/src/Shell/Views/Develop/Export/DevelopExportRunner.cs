using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Localization;
using Negaflow.Shell.Print;

namespace Negaflow.Shell.Views.Develop.Export;

/// <summary>출력 패널이 고른 설정으로 파일을 씁니다. UI 이벤트와 다른 이유입니다.</summary>
internal sealed class DevelopExportRunner
{
    private readonly DevelopExportPanel view;
    private readonly OutputTaskGroup outputTasks = new();
    internal Task DrainAsync() => outputTasks.DrainAsync();
    internal bool IsRunning => outputTasks.IsRunning;

    /// <summary>마지막 내보내기에서 나간 사진 파일입니다.</summary>
    internal IReadOnlyList<string> LastFiles { get; private set; } = [];

    /// <summary>설정을 넘기면 이번에만 씁니다. 넘기지 않으면 패널의 값입니다.</summary>
    internal Task RunExportAsync(ExportSettings? settings = null, SoftProofPreferences? proof = null) =>
        RunTrackedAsync(() => RunExportCoreAsync(settings ?? view.exportSettings, proof));

    internal Task RunQuickExportAsync(QuickExportSettings? settings = null, SoftProofPreferences? proof = null) =>
        RunTrackedAsync(() => RunQuickExportCoreAsync(settings ?? view.quickExportSettings, proof));

    private async Task RunTrackedAsync(Func<Task> operation)
    {
        try
        {
            await outputTasks.RunAsync(() =>
            {
                view.ClearFailures();
                LastFiles = [];
                // 도는 동안에는 **동작 단추만** 잠급니다. 알약 전체를 잠그면 폴더 열기까지 죽고,
                // 되살리는 것은 `RefreshPreview` 의 `IsActionEnabled` 뿐이라 알약이 영영 꺼진
                // 채로 남습니다 - 내보내기가 딱 한 번만 되던 원인입니다. macOS 도
                // `isActionEnabled` 만 씁니다.
                view.RefreshPreview();
                return operation();
            });
        }
        finally { view.RefreshPreview(); }
    }

    /// <summary>
    /// 한 장짜리 내보내기가 도는 동안 엔진 진행도를 알약·고리에 얹습니다.
    /// </summary>
    /// <remarks>
    /// 없으면 <c>0/1</c> 로 시작해 끝날 때까지 그대로라 <b>0% 가 붙박여</b> 멈춘 것처럼
    /// 보였습니다. 엔진은 이미 단계별 비용으로 진행도를 내고 있었고, 화면만 읽지 않았습니다.
    /// 콜백은 워커 스레드에서 오므로 UI 스레드로 넘깁니다.
    /// </remarks>
    private Action<double> ReportSingleFrameProgress(Action<ExportProgress> report)
    {
        return fraction =>
        {
            ExportProgress value = new(0, 1, fraction);
            if (!view.DispatcherQueue.TryEnqueue(() => report(value)))
            {
                // 창이 닫히는 중이면 큐가 받지 않습니다. 진행 표시는 그대로 두면 됩니다.
            }
        };
    }

    internal DevelopExportRunner(DevelopExportPanel view) => this.view = view;

    /// <summary>
    /// 사이드카가 어느 판이 만든 파일인지 남깁니다. macOS 사이드카는
    /// <c>NegaflowProductVersion.applicationVersion()</c> — 곧 세 자리를 적으므로 같은 자리를
    /// 씁니다. 어셈블리 판을 그대로 쓰면 같은 빌드가 낸 파일이 두 플랫폼에서 다르게 적힙니다.
    /// </summary>
    internal static string ShellVersion => NegaflowProductVersion.Current;

    private ExportArtifactSnapshot CaptureArtifacts(ExportBatchPlan plan, ExportEncodingOptions encoding) =>
        ExportArtifactSnapshot.Capture(plan.Snapshot, plan.DestinationPath, plan.Settings, encoding,
            plan.Settings.WriteSidecar ? view.libraryHost?.FrameRecord(plan.FrameId)?["params"] as JsonObject : null,
            ShellVersion, view.engineVersion);

    /// <summary>사진이 나간 뒤 옆에 둘 파일들을 씁니다. 여기서 실패해도 사진은 남습니다.</summary>
    private async Task<bool> WriteExportArtifactsAsync(
        ExportBatchPlan plan,
        ExportArtifactSnapshot snapshot,
        DevelopExportResult? result,
        ExportEncodingOptions encoding)
    {
        if (await Task.Run(() => ExportArtifactWriter.Write(snapshot, result)) is { } failure)
        {
            ExportTrace.Write("  artifacts failed: " + failure);
            return false;
        }
        if (!plan.Settings.WriteMainFlatMaster)
        {
            return true;
        }
        // **한 장을 두 번 현상하는 자리입니다.** 무보정본을 켜 두면 단추 한 번에 현상이
        // 두 번 돕니다 — 걸린 시간이 갑절로 보이는 이유가 여기라면 이 줄이 말해 줍니다.
        using (ExportTrace.Measure("  flat master (두 번째 현상)"))
        {
            return await WriteMainFlatMasterAsync(plan, WithoutProfile(encoding));
        }
    }

    private static ExportFailure ArtifactFailure(ExportBatchPlan plan) =>
        new(plan.Label, AppResources.Get("exportArtifactsFailed", "Text"));

    /// <summary>
    /// 이 사진들을 게시할 때 쓸 프린터 ICC 입니다.
    /// </summary>
    /// <remarks>
    /// macOS <c>selectedPrinterOutputProfile</c> 과 같은 규칙입니다 — <b>현상 대상이 PRINT 인
    /// 사진이 하나라도 있으면</b> 프린터 출력 프로파일을 읽고, 있어야 하는데 없으면
    /// <see cref="PrintOutputProfileChoice.Missing"/> 이며 부르는 쪽이 멈춥니다. 인화 탭의
    /// C-print 프로파일은 인화 판 내보내기에만 쓰므로 여기서 읽지 않습니다. 읽은 프로파일은
    /// <see cref="ForFrame"/> 로 PRINT 사진에만 실립니다.
    /// </remarks>
    private PrintOutputProfileChoice OutputProfileFor(
        IReadOnlyList<LibraryFrameSnapshot> frames,
        SoftProofPreferences? proof,
        DevelopExportFormat format = DevelopExportFormat.Png16) =>
        // DNG는 선택한 표준 RGB의 선형 값과 ColorMatrix를 기록한다. 프린터 ICC 변환은 적용하지 않는다.
        format == DevelopExportFormat.Dng16
            ? PrintOutputProfileChoice.None
            : view.workspaceState is { } state
                ? PrintOutputProfile.ForDevelop(frames, proof ?? state.Current.SoftProof)
                : PrintOutputProfileChoice.None;

    /// <summary>고른 프로파일을 인코딩 값에 실어 줍니다.</summary>
    private static ExportEncodingOptions With(
        ExportEncodingOptions encoding,
        PrintOutputProfileChoice profile) =>
        profile.Profile is { } bytes ? encoding with { OutputIccProfile = bytes } : encoding;

    /// <summary>
    /// 한 장의 인코딩입니다. PRINT 사진만 프린터 프로파일을 받고 MAIN 사진은 이름 있는
    /// 색공간으로 나갑니다 — macOS <c>ExportFramePipeline</c> 의
    /// <c>requiresPrinterOutputProfile</c> 입니다. 섞어 고른 묶음에서 MAIN 사진까지 프린터
    /// 색으로 나가던 자리입니다.
    /// </summary>
    private static ExportEncodingOptions ForFrame(
        LibraryFrameSnapshot frame,
        ExportEncodingOptions encoding) =>
        frame.DevelopTarget == DevelopTarget.Print
            ? encoding
            : encoding with { OutputIccProfile = null };

    /// <summary>
    /// 무보정본은 언제나 MAIN 이라 프린터 프로파일을 싣지 않습니다(macOS
    /// <c>writePaired</c> 의 <c>outputProfile: nil</c>).
    /// </summary>
    private static ExportEncodingOptions WithoutProfile(ExportEncodingOptions encoding) =>
        encoding with { OutputIccProfile = null };

    /// <summary>
    /// 출력 패널의 내보내기입니다. 빠른 내보내기와 같은 경로를 쓰되 목적지와 형식을 사용자가
    /// 정한 값으로 씁니다.
    /// </summary>
    private async Task RunExportCoreAsync(ExportSettings chosen, SoftProofPreferences? proof)
    {
        if (view.panel?.SelectedFrame is not { } frame)
        {
            return;
        }
        ExportSettings settings = chosen.Normalize();
        PrintOutputProfileChoice profile = OutputProfileFor(SelectedExportFrames(frame), proof, settings.Format);
        if (!HasRequiredProfile(profile))
        {
            return;
        }
        ExportTrace.Write(
            $"export press frame={frame.Id} format={settings.Format} " +
            $"icc={(profile.Profile is { } profileBytes ? profileBytes.Length : 0)} " +
            $"sidecar={settings.WriteSidecar} raw={settings.WriteOriginalRaw} " +
            $"flat={settings.WriteMainFlatMaster}");
        using IDisposable _pressed = ExportTrace.Measure("export total");
        if (!SaveBeforeExport())
        {
            return;
        }
        ExportEncodingOptions encoding = With(settings.ToEncodingOptions(), profile);
        IReadOnlyList<LibraryFrameSnapshot> selection = SelectedExportFrames(frame);
        await RunPlansAsync(
            selection.Count > 1
                ? ExportBatchCoordinator.Plan(selection, settings, RollFor)
                // 이미 있는 파일이면 빈 이름을 찾습니다. 배치는 이 자리를 지나는데 한 장은
                // 지나지 않아, 같은 사진을 두 번째로 내보내면 언제나 `destination_exists` 였습니다.
                : [new ExportBatchPlan(frame, settings, ExportBatchCoordinator.UniquePath(
                    settings.Destination.PathFor(
                        frame.SourcePath,
                        ExportNamingContexts.For(frame, RollFor(frame), settings.SequenceStart)),
                    settings,
                    frame.SourcePath))],
            plan => ForFrame(plan.Snapshot, encoding),
            view.ReportExportProgress);
    }

    /// <summary>
    /// 빠른 내보내기입니다. macOS <c>quickExportSelection()</c> 과 같습니다.
    /// </summary>
    /// <remarks>
    /// <para>
    /// macOS 는 본 내보내기와 <b>같은</b> <c>startExportBatch</c> 를 부르되 사이드카·무보정본·
    /// 원본 사본을 남기지 않고 이름 규칙을 기본값으로 고정합니다. 고른 사진이 여럿이면 그
    /// 전부가 나갑니다.
    /// </para>
    /// <para>
    /// 이 함수가 없어서 <c>RunQuickExport</c> 대리자를 꽂지 않은 화면 — <b>인화뷰 좌측
    /// 내보내기 탭</b> — 의 빠른 내보내기 단추는 눌러도 아무 일이 없었습니다. 기본 동작을
    /// 패널이 스스로 들고 있어야 두 화면이 같이 삽니다.
    /// </para>
    /// </remarks>
    private async Task RunQuickExportCoreAsync(QuickExportSettings quick, SoftProofPreferences? proof)
    {
        if (view.panel?.SelectedFrame is not { } frame)
        {
            return;
        }
        PrintOutputProfileChoice profile = OutputProfileFor(SelectedExportFrames(frame), proof);
        if (!HasRequiredProfile(profile))
        {
            return;
        }
        ExportTrace.Write(
            $"quick export press frame={frame.Id} format={quick.Format} " +
            $"icc={(profile.Profile is { } quickBytes ? quickBytes.Length : 0)}");
        using IDisposable _pressed = ExportTrace.Measure("quick export total");
        if (!SaveBeforeExport())
        {
            return;
        }
        ExportSettings settings = quick.ToBatchSettings().Normalize();
        ExportEncodingOptions encoding = With(quick.Encoding, profile);
        IReadOnlyList<LibraryFrameSnapshot> selection = SelectedExportFrames(frame);
        await RunPlansAsync(
            selection.Count > 1
                ? ExportBatchCoordinator.Plan(selection, settings, RollFor)
                // **이름은 카드 이름입니다.** 앞 판은 이름 문맥 없이 원본 경로만 넘겨서
                // `{name}` 이 원본 스캔 파일 이름으로 풀렸습니다 — 같은 사진을 본 내보내기로
                // 내면 `사진 48.tif`, 빠른 내보내기로 내면 `OpticFilm8100-0002.jpg` 가 나와
                // 두 파일이 같은 사진인지 알 수 없었습니다. macOS `quickExport(_:)` 도 본
                // 내보내기와 같은 `exportBaseName(for:)` 을 쓰고 순번만 1 로 고정합니다.
                : [new ExportBatchPlan(frame, settings, ExportBatchCoordinator.UniquePath(
                    quick.Destination.PathFor(
                        frame.SourcePath,
                        view.sync.QuickNamingContextFor(frame))))],
            plan => ForFrame(plan.Snapshot, encoding),
            view.ReportQuickExportProgress);
    }

    private LibraryRollSnapshot? RollFor(LibraryFrameSnapshot frame) =>
        view.libraryHost?.RollFor(frame.Id);

    private bool HasRequiredProfile(PrintOutputProfileChoice profile)
    {
        if (profile.Missing)
        {
            view.ReportFailure(AppResources.Get("printOutputProfileRequired", "Text"));
        }
        return !profile.Missing;
    }

    /// <summary>
    /// 편집은 메모리에만 있었으므로, 현상하기 전에 저장해 파일과 catalog 가 어긋나지 않게 합니다.
    /// </summary>
    private bool SaveBeforeExport()
    {
        using IDisposable _save = ExportTrace.Measure("  save");
        if (view.panel?.Save() == CatalogStoreError.None)
        {
            return true;
        }
        view.ReportFailure(AppResources.Get("developExportSaveFailed", "Text"));
        return false;
    }

    /// <summary>
    /// 같은 원본을 조정 없이 MAIN 으로 한 번 더 현상합니다. 인코딩은 본 산출물과 같게 두어
    /// 두 파일이 같은 형식·같은 크기로 나란히 놓이게 합니다.
    /// </summary>
    private async Task<bool> WriteMainFlatMasterAsync(ExportBatchPlan plan, ExportEncodingOptions encoding)
    {
        if (view.libraryHost is null) { return false; }
        bool succeeded = false;
        _ = await view.libraryHost.ExportAsync(
            ExportFlatMaster.Neutralize(plan.Snapshot), ExportFlatMaster.PathFor(plan.DestinationPath),
            plan.Format,
            outcome =>
            {
                succeeded = outcome is { Kind: DevelopExportOutcomeKind.Completed, Result.Succeeded: true };
                view.SetOutputStatus(DevelopExportOutcomeText.For(outcome));
            }, encoding);
        return succeeded;
    }

    /// <summary>
    /// 내보낼 대상입니다. 라이브러리에서 여러 장을 골랐으면 그 목록이고, 아니면 지금 보고 있는
    /// 한 장입니다 — macOS 의 <c>exportSelection</c> 과 같은 규칙입니다.
    /// </summary>
    internal IReadOnlyList<LibraryFrameSnapshot> SelectedExportFrames(LibraryFrameSnapshot current)
    {
        IReadOnlyList<LibraryFrameSnapshot> selected = view.libraryHost?.SelectedFrames ?? [];
        return selected.Count > 1 ? selected : [current];
    }

    /// <summary>
    /// 세워 둔 계획을 모두 내보냅니다. 본 내보내기와 빠른 내보내기가 같이 씁니다. 한 장이 실패해도 나머지는 계속 나가고, 실패한 출력은 이유와 함께 남아 그것만 다시
    /// 낼 수 있습니다.
    /// </summary>
    private async Task RunPlansAsync(
        IReadOnlyList<ExportBatchPlan> plans,
        Func<ExportBatchPlan, ExportEncodingOptions> encodingFor,
        Action<ExportProgress> report)
    {
        if (view.libraryHost is not { } library || plans.Count == 0)
        {
            return;
        }
        // 부속 파일에 적을 값은 사진이 나가기 전에 붙잡습니다. 도는 동안 고친 값이 섞이지 않습니다.
        Dictionary<string, ExportArtifactSnapshot> artifacts = plans.ToDictionary(
            plan => plan.DestinationPath,
            plan => CaptureArtifacts(plan, encodingFor(plan)),
            StringComparer.OrdinalIgnoreCase);
        List<ExportBatchItem> completed = [];
        List<ExportBatchPlan> failed = [];
        List<ExportFailure> failures = [];
        var coordinator = new ExportBatchCoordinator(library)
        {
            // 한 장짜리는 0/1 로 시작해 끝날 때까지 그대로라 엔진 진행도를 대신 얹습니다.
            FrameProgress = plans.Count == 1 ? ReportSingleFrameProgress(report) : null,
        };
        int finished = 0;
        LastFiles = [];
        report(new ExportProgress(0, plans.Count));
        coordinator.ItemChanged += (_, item) =>
        {
            if (item.State is ExportBatchItemState.Running)
            {
                return;
            }
            if (item.Outcome is { } outcome)
            {
                // **결과를 기록에 남깁니다.** 앞 판은 걸린 시간만 적어서, 내보내기가 즉시
                // 거부돼도 기록에는 걸린 시간 한 줄만 남았습니다.
                ExportTrace.Write(
                    $"  outcome {outcome.Kind} -> {DevelopPanelState.Describe(outcome)} " +
                    $"path={item.Plan.DestinationPath}");
            }
            if (item.State == ExportBatchItemState.Succeeded)
            {
                completed.Add(item);
            }
            else if (item.State == ExportBatchItemState.Failed)
            {
                failed.Add(item.Plan);
                failures.Add(new ExportFailure(item.Plan.Label, item.Outcome is { } reason
                    ? DevelopExportOutcomeText.For(reason, item.Plan.SourcePath)
                    : AppResources.Get("developExportFolderFailed", "Text")));
            }
            ++finished;
            report(new ExportProgress(finished, plans.Count));
        };
        try
        {
            ExportTrace.Write(
                $"  batch start files={plans.Count} slots={DevelopExportCoordinator.MaximumConcurrentExports}");
            using IDisposable _batch = ExportTrace.Measure("  batch");
            ExportBatchSummary summary = await coordinator.RunAsync(plans, encodingFor);
            LastFiles = [.. completed.Select(item => item.Plan.DestinationPath)];
            int artifactFailures = 0;
            foreach (ExportBatchItem item in completed)
            {
                if (!await WriteExportArtifactsAsync(
                        item.Plan,
                        artifacts[item.Plan.DestinationPath],
                        item.Outcome?.Result,
                        encodingFor(item.Plan)))
                {
                    ++artifactFailures;
                    failures.Add(ArtifactFailure(item.Plan));
                }
            }
            ExportTrace.Write(
                $"  batch done ok={summary.Succeeded}/{summary.Total} artifacts_failed={artifactFailures}");
        }
        finally
        {
            report(ExportProgress.Idle);
        }
        view.ReportFailures(
            failures,
            failed.Count == 0
                ? null
                : () => RunTrackedAsync(() =>
                    RunPlansAsync(ExportBatchCoordinator.Replan(failed), encodingFor, report)));
    }
}
