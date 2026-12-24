using System.Text.Json.Nodes;
using Negaflow.Shell.Services;
using Negaflow.Shell.Views;
using Negaflow.Shell.Views.Library.Scanner;

namespace Negaflow.Shell.Agent;

/// <summary>라이브러리 스캔 패널과 같은 세션으로 스캔합니다.</summary>
internal sealed class AgentScanner(WorkspaceShellView shell, LibraryHostService library) : IAgentScanner
{
    private const int ReportedPhotos = 40;

    private HashSet<string>? before;
    private bool starting;
    private string? error;

    private ScanSessionHost Host => shell.ScannerSession;

    private LibraryScanPanel Panel => shell.LibraryWorkspace.ControlsPanel.ScanPanel;

    public ScanSessionController? Session
    {
        get
        {
            if (Host.Session is { } existing)
            {
                return existing;
            }
            ScanSessionController? created = Host.Ensure();
            created?.Refresh();
            return created;
        }
    }

    public bool HasPreview => !Host.FlatbedPreview.IsEmpty;

    public bool IsRunning => starting || Host.Session?.IsScanning == true;

    public JsonNode? Status
    {
        get
        {
            if (Host.Session is not { } session || (before is null && !session.IsScanning))
            {
                return null;
            }
            bool batch = session.Progress is { BatchTotal: > 1 };
            string[] scanned = before is { } known
                ? [.. library.Frames.Where(frame => !frame.IsPreviewScan && !known.Contains(frame.Id))
                    .TakeLast(ReportedPhotos).Select(frame => AgentPhotoIndex.Reference(frame.Id))]
                : [];
            return AgentJson.Fields(
                ("running", IsRunning),
                ("fraction", session.Progress is { } step && IsRunning ? Math.Round(step.Fraction, 2) : null),
                ("frame", batch ? session.Progress!.BatchIndex : null),
                ("frames", batch ? session.Progress!.BatchTotal : null),
                ("new_photos", scanned.Length > 0 ? AgentJson.Array(scanned) : null),
                ("error", IsRunning ? null : error ?? session.LastFailureDetail ?? session.LastFailureName));
        }
    }

    public void Start(bool preview)
    {
        before = [.. library.Frames.Select(frame => frame.Id)];
        error = null;
        starting = true;
        _ = RunAsync(preview);
    }

    public void FindFrames()
    {
        PreviewLuminance preview = Host.FlatbedPreview;
        _ = Host.Session?.RefreshRegions(
            preview.Values, preview.Width, preview.Height, preview.PhysicalWidthMm, preview.PhysicalHeightMm);
        FramesChanged();
    }

    public void FramesChanged() => Panel.OnOverlayRegionsChanged();

    private async Task RunAsync(bool preview)
    {
        try
        {
            // 요청에 먼저 답한 뒤 시작합니다. 스캔 준비가 화면 스레드를 잠시 잡습니다.
            await Task.Yield();
            await (preview ? Panel.PreviewScanFromMenuAsync() : Panel.ScanFrameFromMenuAsync());
        }
        catch (Exception failure) when (failure is not OutOfMemoryException)
        {
            error = failure.Message;
        }
        finally
        {
            starting = false;
        }
    }
}
