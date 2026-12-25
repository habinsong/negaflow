using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Services;
using Negaflow.Shell.Views;
using Negaflow.Shell.Views.Library.Scanner;

namespace Negaflow.Shell.Agent;

/// <summary>라이브러리 스캔 패널과 같은 세션으로 스캔합니다.</summary>
internal sealed class AgentScanner(WorkspaceShellView shell, LibraryHostService library) : IAgentScanner
{
    private HashSet<string>? before;
    private string[]? arrived;
    private int requested;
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
            bool batch = IsRunning && session.Progress is { BatchTotal: > 1 };
            string[] scanned = arrived ?? Arrived();
            int missing = IsRunning ? 0 : Math.Max(0, requested - scanned.Length);
            return AgentJson.Fields(
                ("running", IsRunning),
                ("fraction", session.Progress is { } step && IsRunning ? Math.Round(step.Fraction, 2) : null),
                ("frame", batch ? session.Progress!.BatchIndex + 1 : null),
                ("frames", batch ? session.Progress!.BatchTotal : null),
                ("new_photos", scanned.Length > 0
                    ? AgentJson.Array(scanned.Select(AgentPhotoIndex.Reference)) : null),
                ("dust_removed", DustRemoved(scanned)),
                ("missing", missing > 0 ? missing : null),
                ("error", IsRunning ? null : error ?? session.LastFailureDetail ?? session.LastFailureName ??
                    InfraredFailure(session)));
        }
    }

    public void Start(bool preview)
    {
        before = [.. library.Frames.Select(frame => frame.Id)];
        arrived = null;
        requested = preview || Host.Session is not { } session ? 0
            : session.UsesFlatbedRegionWorkflow ? session.Regions.Count : session.Options.BatchCount;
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

    /// <summary>이번 스캔으로 들어온 사진.</summary>
    private string[] Arrived() => before is not { } known ? [] : [.. library.Frames
        .Where(frame => !frame.IsPreviewScan && !frame.IsVirtualCopy && !known.Contains(frame.Id))
        .Select(frame => frame.Id)];

    /// <summary>사진마다 적외선 채널로 지운 결함 수.</summary>
    private JsonObject? DustRemoved(string[] ids)
    {
        (string, JsonNode?)[] counts = [.. library.Frames.Where(frame => ids.Contains(frame.Id)).SelectMany(frame =>
            (frame.DefectRecipe?.Items ?? []).Where(item => item.Kind == DefectEditKind.Infrared)
                .Select(item => (AgentPhotoIndex.Reference(frame.Id), (JsonNode?)item.Label.Value)))];
        return counts.Length > 0 ? AgentJson.Fields(counts) : null;
    }

    /// <summary>컬러는 들어왔지만 적외선을 얻지 못한 첫 사진.</summary>
    private static string? InfraredFailure(ScanSessionController session) =>
        session.LastInfraredFailure is (int frame, string reason) ? $"frame {frame}: {reason}" : null;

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
            arrived = Arrived();
            starting = false;
        }
    }
}
