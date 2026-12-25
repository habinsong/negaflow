using Microsoft.UI.Xaml.Controls;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Localization;
using Negaflow.Shell.Print;

namespace Negaflow.Shell.Views.Print.Export;

/// <summary>
/// 인화뷰의 내보내기 · 빠른 내보내기입니다. macOS <c>exportPrintSelectionToFolder</c> ·
/// <c>quickExportPrintSelection</c> 자리입니다.
/// </summary>
/// <remarks>
/// <para>
/// 현상뷰와 같은 <c>ExportSection</c> 을 쓰지만 나가는 그림이 다릅니다 — 현상뷰는 사진
/// 한 장이고 인화뷰는 <b>판에 얹은 합성본</b>입니다(macOS 는 같은 배치에
/// <c>printComposition:</c> 을 얹어 보냅니다). Windows 는 그 합성을
/// <see cref="PrintSheetWriter"/> 가 이미 하고 있으므로 그것을 씁니다.
/// </para>
/// <para>
/// 폴더는 <b>묻지 않습니다</b>. macOS 도 <c>exportFolderURL</c> · <c>quickExportFolderURL</c>
/// 로 바로 씁니다 — 어디로 나갈지는 출력 탭에서 이미 고른 값입니다.
/// </para>
/// </remarks>
internal sealed class PrintSheetExportRunner
{
    private readonly Func<IReadOnlyList<LibraryFrameSnapshot>> sources;
    private readonly Func<WorkspacePresentationState?> state;
    private readonly Panel textRasterHost;
    private readonly Action<string?> reportFailure;
    private readonly Action<bool, ExportProgress> progress;
    private readonly Func<string, System.Text.Json.Nodes.JsonObject?> frameParameters;
    private readonly Func<string> engineVersion;
    private readonly Func<LibraryFrameSnapshot, byte[]?>? thumbnailJpeg;

    private bool isRunning;
    private readonly OutputTaskGroup outputTasks = new();
    internal Task DrainAsync() => outputTasks.DrainAsync();

    /// <summary>인화 패키지를 쓰는 중인지입니다. 카탈로그 수동 복구·재설치가 이 동안 기다립니다.</summary>
    internal bool IsRunning => isRunning || outputTasks.IsRunning;

    /// <summary>마지막 내보내기에서 나간 판 파일입니다.</summary>
    internal IReadOnlyList<string> LastFiles { get; private set; } = [];

    /// <param name="reportFailure">
    /// 판을 내지 못한 이유를 받습니다. 새로 내보내기 시작하면 빈 값으로 앞 실패를 거둡니다.
    /// </param>
    internal PrintSheetExportRunner(
        Func<IReadOnlyList<LibraryFrameSnapshot>> sources,
        Func<WorkspacePresentationState?> state,
        Panel textRasterHost,
        Action<string?> reportFailure,
        Action<bool, ExportProgress>? progress = null,
        Func<string, System.Text.Json.Nodes.JsonObject?>? frameParameters = null,
        Func<string>? engineVersion = null,
        Func<LibraryFrameSnapshot, byte[]?>? thumbnailJpeg = null)
    {
        this.sources = sources;
        this.state = state;
        this.textRasterHost = textRasterHost;
        this.reportFailure = reportFailure;
        this.progress = progress ?? ((_, _) => { });
        this.frameParameters = frameParameters ?? (_ => null);
        this.engineVersion = engineVersion ?? (() => "unknown");
        this.thumbnailJpeg = thumbnailJpeg;
    }

    /// <summary>출력 탭의 "내보내기" 폴더로, 고른 형식으로 판을 씁니다.</summary>
    internal Task RunExportAsync(ExportSettings settings, SoftProofPreferences? proof = null) =>
        outputTasks.RunAsync(() => RunAsync(settings, proof, quick: false));

    /// <summary>출력 탭의 "빠른 내보내기" 폴더로, 고른 형식으로 판을 씁니다.</summary>
    internal Task RunQuickExportAsync(QuickExportSettings settings, SoftProofPreferences? proof = null) =>
        // 빠른 내보내기는 폴더·형식·품질·dpi 만 다릅니다. 부속 파일은 macOS 와 같이 전부 끕니다.
        outputTasks.RunAsync(() => RunAsync(
            new ExportSettings
            {
                FolderPath = settings.FolderPath,
                Format = settings.Format,
                JpegQuality = settings.JpegQuality,
                Dpi = settings.Dpi,
            },
            proof,
            quick: true));

    private async Task RunAsync(ExportSettings settings, SoftProofPreferences? proof, bool quick)
    {
        string destinationFolder = settings.FolderPath;
        Negaflow.Interop.DevelopExportFormat format = settings.Format;
        double jpegQuality = settings.JpegQuality;
        if (isRunning)
        {
            return;
        }
        LastFiles = [];
        IReadOnlyList<LibraryFrameSnapshot> selection = sources();
        if (state() is not { } presentation || selection.Count == 0)
        {
            return;
        }
        if (string.IsNullOrWhiteSpace(destinationFolder))
        {
            // 폴더를 한 번도 고르지 않았습니다. 어디로 나갈지 모르는 채로 쓰지 않습니다.
            reportFailure(AppResources.Get("developExportFolderFailed", "Text"));
            return;
        }

        // 인화소 ICC 를 고릅니다. macOS `selectedPrintWorkspaceOutputProfile` 과 같은 규칙이며,
        // 있어야 하는데 없으면 **내보내지 않고** 알립니다 — 그대로 내면 랩이 받는 색이 달라집니다.
        PrintOutputProfileChoice profile = format == Negaflow.Interop.DevelopExportFormat.Dng16
            ? PrintOutputProfileChoice.None
            : PrintOutputProfile.For(selection, presentation.Current.Print, proof ?? presentation.Current.SoftProof);
        if (profile.Missing)
        {
            reportFailure(AppResources.Get("printOutputProfileRequired", "Text"));
            return;
        }

        // 낱장이냐 패키지냐로 부속 파일 정책이 갈립니다. macOS 도 같은 자리에서 갈라
        // 패키지에는 사이드카·원본 사본·MAIN 을 넘기지 않습니다.
        bool package = PrintPreferences.PackageModeFor(presentation.Current.Print.LayoutMode)
            is not null;
        ExportSettings artifactSettings =
            PrintSheetArtifactPolicy.For(settings, quick, package);

        isRunning = true;
        reportFailure(null);
        // 판을 쓰는 동안 도구 모음의 원형 표시를 돌립니다. 장수를 알고 있으므로 현상뷰와
        // 같은 방식으로 0/장수 에서 시작합니다.
        progress(quick, new ExportProgress(0, selection.Count));
        try
        {
            ExportTrace.Write(
                $"print sheet press frames={selection.Count} format={format} " +
                $"icc={(profile.Profile is { } bytes ? bytes.Length : 0)} space={settings.EffectiveColorSpace}");
            using IDisposable _pressed = ExportTrace.Measure("print sheet total");
            PrintSheetWriteResult result = await PrintSheetWriter.WriteAsync(
                selection,
                presentation.Current.Print.AtExportDpi(settings.Dpi),
                destinationFolder,
                LibraryFrameNaming.DisplayName(selection[0]),
                textRasterHost,
                format,
                jpegQuality,
                profile.Profile,
                // 원본 현상은 전체의 70%까지만 표시한다. 최종 판이 저장되기 전에 완료로 보이면 안 된다.
                developed => progress(quick, new ExportProgress(0, 1, 0.7 * developed / selection.Count)),
                settings.TiffCompression,
                thumbnailJpeg,
                // 출력 탭의 Delivery 줄에 보이는 값과 같은 것입니다(JPEG 은 sRGB). 인화소 ICC 가
                // 있으면 엔진이 그것을 먼저 씁니다.
                settings.EffectiveColorSpace);
            // 실패는 어느 단계에서 멈췄는지를 남깁니다. "쓰지 못했습니다" 만으로는 다시
            // 눌러 보는 것 말고 사용자가 할 수 있는 일이 없습니다 - 스캔 실패 줄과 같은
            // 규칙입니다.
            //
            // **결과는 `ExportTrace` 에 남깁니다.** 앞 판은 `PreviewTrace` 에만 적었는데
            // 그것은 개발자 모드에서만 켜지는 기록이라(`preview-trace.on`), 실기에서는
            // 인화 내보내기가 무엇을 했는지 **어디에도 남지 않았습니다** — 현상 내보내기는
            // `export-trace.txt` 에 남는데 인화만 비어 있었습니다. 자세한 줄은 그대로
            // 개발자 모드 기록에도 남깁니다.
            string outcome =
                $"  outcome {result.Status} pages={result.Paths.Count} " +
                $"sources={selection.Count} folder={destinationFolder}";
            ExportTrace.Write(outcome);
            LastFiles = result.Paths;
            foreach (string written in result.Paths)
            {
                ExportTrace.Write($"    wrote {written}");
            }
            PreviewTrace.Write(
                $"print sheet export status={result.Status} count={result.Paths.Count} " +
                $"sources={selection.Count} folder={destinationFolder}");
            // **부속 파일은 그림이 나간 뒤입니다.** 낱장은 사진 하나에 판 하나이므로 판마다
            // 그 사진의 사이드카·원본 사본·MAIN 을 놓습니다. 실패하면 성공으로 적지 않습니다.
            string? artifactFailure = result.IsSuccess && !package &&
                PrintSheetArtifactPolicy.WritesAnything(artifactSettings)
                ? await WriteArtifactsAsync(
                    selection, result.Paths, artifactSettings, profile.Profile)
                : null;
            if (!result.IsSuccess || artifactFailure is not null)
            {
                reportFailure(AppResources.Get("printExportFailed", "Text") + " - " +
                    (artifactFailure ?? result.Status.ToString()));
            }
        }
        finally
        {
            isRunning = false;
            progress(quick, ExportProgress.Idle);
        }
    }

    /// <summary>
    /// 낱장 판마다 부속 파일을 냅니다. 실패한 첫 이유를 돌려주고, 없으면 <c>null</c> 입니다.
    /// </summary>
    /// <remarks>
    /// 레시피는 <b>판이 나가기 전</b>에 붙잡습니다. 굽는 동안 사용자가 감마나 배율을 바꿔도
    /// 사이드카는 나간 그림과 같은 값을 답니다 - 현상뷰 내보내기와 같은 규칙입니다.
    /// </remarks>
    private async Task<string?> WriteArtifactsAsync(
        IReadOnlyList<LibraryFrameSnapshot> selection,
        IReadOnlyList<string> sheetPaths,
        ExportSettings settings,
        byte[]? outputIccProfile)
    {
        ExportEncodingOptions encoding = settings.ToEncodingOptions() with
        {
            OutputIccProfile = outputIccProfile,
        };
        int pairs = Math.Min(selection.Count, sheetPaths.Count);
        List<ExportArtifactSnapshot> snapshots = new(pairs);
        for (int index = 0; index < pairs; ++index)
        {
            snapshots.Add(PrintSheetArtifacts.Capture(
                selection[index],
                sheetPaths[index],
                settings,
                encoding,
                frameParameters(selection[index].Id),
                Negaflow.Shell.Views.Develop.Export.DevelopExportRunner.ShellVersion,
                engineVersion()));
        }
        IReadOnlyList<string> failures = await PrintSheetArtifacts.WriteAsync(snapshots);
        if (settings.WriteMainFlatMaster)
        {
            for (int index = 0; index < pairs; ++index)
            {
                if (!await PrintSheetArtifacts.WriteMainFlatMasterAsync(
                        selection[index], sheetPaths[index], settings, outputIccProfile))
                {
                    return "main_flat_master_failed";
                }
            }
        }
        foreach (string written in sheetPaths)
        {
            ExportTrace.Write($"    artifacts beside {written}");
        }
        return failures.Count > 0 ? failures[0] : null;
    }
}
