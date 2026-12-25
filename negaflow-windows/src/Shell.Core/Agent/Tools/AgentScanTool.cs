using System.Globalization;
using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Interop;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>스캐너 플러그인으로 프리뷰·본 스캔을 돌립니다. 쓸 수 있는 기능은 스캐너가 보고한 것만입니다.</summary>
internal sealed class AgentScanTool(IAgentScanner scanner, IAgentWorkspace workspace) : IAgentTool
{
    private enum Action { Status, Detect, Setup, Preview, FindFrames, SetFrames, Scan, Cancel }

    private static readonly (string, Action)[] Actions =
    [
        ("status", Action.Status), ("detect", Action.Detect), ("setup", Action.Setup), ("preview", Action.Preview),
        ("find_frames", Action.FindFrames), ("set_frames", Action.SetFrames), ("scan", Action.Scan),
        ("cancel", Action.Cancel),
    ];

    private static readonly (string, FlatbedFrameFormat)[] FrameFormats =
        [.. Enum.GetValues<FlatbedFrameFormat>().Select(format => (AgentJson.Name(format), format))];

    public string Name => "scan";

    public AgentToolEffect EffectOf(AgentArguments arguments) =>
        arguments.OptionalString("action") is null or "status" ? AgentToolEffect.Read : AgentToolEffect.Change;

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        Action action = arguments.Choice("action", Actions) ?? Action.Status;
        ScanSessionController session = scanner.Session ??
            throw new AgentToolException("the scanner is not ready yet; try again in a moment");
        if (action == Action.Status)
        {
            return new AgentReply(Status(session));
        }
        if (action == Action.Cancel)
        {
            // 스캔 중에 끊으면 스캐너가 다음 스캔을 받지 못합니다. 앱에도 취소 단추가 없습니다.
            throw new AgentToolException("negaflow for Windows cannot stop a running scan; wait for it with job");
        }
        if (session.IsScanning)
        {
            throw new AgentToolException("a scan is already running; wait for it with job");
        }
        if (action == Action.Detect)
        {
            session.Refresh();
            await session.RefreshDevicesAsync(cancellationToken);
            return new AgentReply(Status(session));
        }
        if (session.SelectedDevice is null)
        {
            throw new AgentToolException(session.State switch
            {
                ScanSessionState.NoPlugin => "the scanner plugin (negaflow-scanner-sane) is not installed",
                ScanSessionState.NeedsApproval => "ask the user to approve the scanner plugin in the library tab",
                _ => "no scanner is connected; ask the user to connect and turn it on, then use detect",
            });
        }
        await SetupAsync(session, arguments, cancellationToken);
        switch (action)
        {
            case Action.Preview when !session.CanPreview:
                throw new AgentToolException("this scanner has no preview scan");
            case Action.Preview:
                scanner.Start(preview: true);
                break;
            case Action.Scan when session.UsesFlatbedRegionWorkflow && session.Regions.Count == 0:
                throw new AgentToolException("run preview first, then check frames before scanning");
            case Action.Scan when !session.CanScan:
                throw new AgentToolException("the scanner is not ready");
            case Action.Scan:
                int count = arguments.Int("count", 1, ScanSessionController.MaximumBatchCount) ?? 1;
                session.UpdateOptions(options => options with { BatchCount = count });
                scanner.Start(preview: false);
                break;
            case Action.FindFrames:
                RequireFlatbedPreview(session);
                session.UpdateOptions(options => options with { FrameDetectionMode = FlatbedFrameDetectionMode.Automatic });
                scanner.FindFrames();
                break;
            case Action.SetFrames:
                SetFrames(session, arguments);
                break;
        }
        return new AgentReply(Status(session));
    }

    private void RequireFlatbedPreview(ScanSessionController session)
    {
        if (!session.UsesFlatbedRegionWorkflow)
        {
            throw new AgentToolException("only flatbed scanners use film frames");
        }
        if (!scanner.HasPreview)
        {
            throw new AgentToolException("run preview first");
        }
    }

    private void SetFrames(ScanSessionController session, AgentArguments arguments)
    {
        RequireFlatbedPreview(session);
        List<FlatbedScanRegion> regions = [];
        foreach (JsonNode? value in arguments["frames"] as JsonArray ?? [])
        {
            AgentArguments frame = new(value);
            AgentRect area = frame.Rect("area") ?? throw new AgentToolException("each frame needs area");
            regions.Add(new FlatbedScanRegion(
                Guid.NewGuid().ToString("D"), area.X, area.Y, area.Width, area.Height, frame.Double("angle", -45, 45) ?? 0));
        }
        if (regions.Count == 0)
        {
            throw new AgentToolException("frames is required");
        }
        session.ClearRegions();
        foreach (FlatbedScanRegion region in regions)
        {
            if (session.AddRegion(region) is null)
            {
                throw new AgentToolException("a frame does not fit this scanner's film area");
            }
        }
        scanner.FramesChanged();
    }

    private static async Task SetupAsync(
        ScanSessionController session,
        AgentArguments arguments,
        CancellationToken cancellationToken)
    {
        if (arguments.OptionalString("device") is { } device && device != session.SelectedDevice?.Id)
        {
            if (session.Devices.All(item => item.Id != device))
            {
                throw new AgentToolException($"unknown device {device}");
            }
            await session.SelectDeviceAsync(device, cancellationToken);
        }
        if (session.Capabilities is not { } capabilities)
        {
            return;
        }
        ScanOptions next = session.Options with
        {
            FilmType = arguments.Choice("film_type", AgentDevelopNames.FilmTypes) ?? session.Options.FilmType,
            ResolutionDpi = OneOf(arguments, "dpi", session.Resolutions) ?? session.Options.ResolutionDpi,
            BitDepth = OneOf(arguments, "bits", session.BitDepths) ?? session.Options.BitDepth,
            ColorMode = ColorMode(arguments, session) ?? session.Options.ColorMode,
            FolderName = arguments.OptionalString("folder_name") ?? session.Options.FolderName,
        };
        if (arguments.Bool("infrared") is { } infrared)
        {
            if (infrared && !capabilities.SupportsInfrared)
            {
                throw new AgentToolException("this scanner has no infrared channel");
            }
            if (infrared && !ScanSessionController.AllowsInfrared(next.FilmType))
            {
                throw new AgentToolException("infrared cleaning does not work on this film type");
            }
            next = next with { Infrared = infrared };
        }
        foreach (string key in (string[])["brightness", "contrast"])
        {
            if (arguments.Has(key))
            {
                throw new AgentToolException($"negaflow for Windows has no scanner {key} control; adjust after scanning");
            }
        }
        if (arguments.Has("target"))
        {
            throw new AgentToolException("set the target after scanning with develop_set");
        }
        session.UpdateOptions(_ => next);
        if (arguments.OptionalString("frame_format") is { } format)
        {
            SetFrameFormat(session, format);
        }
    }

    private static int? OneOf(AgentArguments arguments, string key, IReadOnlyList<int> choices) =>
        arguments.Int(key) is not { } value ? null
        : choices.Contains(value) ? value
        : throw new AgentToolException($"{key} must be one of {string.Join(", ", choices)}");

    private static string? ColorMode(AgentArguments arguments, ScanSessionController session)
    {
        if (arguments.OptionalString("color_mode") is not { } wanted)
        {
            return null;
        }
        return session.ColorModes.FirstOrDefault(mode => string.Equals(mode, wanted, StringComparison.OrdinalIgnoreCase)) ??
            throw new AgentToolException($"color_mode must be one of {string.Join(", ", session.ColorModes.Select(Lower))}");
    }

    private static string Lower(string mode) => mode.ToLowerInvariant();

    private static void SetFrameFormat(ScanSessionController session, string text)
    {
        string[] parts = text.Split('x');
        if (parts.Length == 2 &&
            double.TryParse(parts[0], NumberStyles.Float, CultureInfo.InvariantCulture, out double width) &&
            double.TryParse(parts[1], NumberStyles.Float, CultureInfo.InvariantCulture, out double height))
        {
            _ = session.SelectCustomFrameRatio();
            if (session.UpdateCustomFrameRatio(width, height) == CustomFrameRatioUpdate.Rejected)
            {
                throw new AgentToolException($"frame_format {text} does not fit this scanner");
            }
            return;
        }
        (string Name, FlatbedFrameFormat Format)[] available =
            [.. FrameFormats.Where(item => session.AvailableFrameFormats.Contains(item.Item2))];
        FlatbedFrameFormat? format = available
            .Where(item => item.Name == text).Select(item => (FlatbedFrameFormat?)item.Format).FirstOrDefault();
        if (format is null)
        {
            throw new AgentToolException(
                $"frame_format must be one of {string.Join(", ", available.Select(item => item.Name))} or like 24x36");
        }
        if (session.Options.FrameFormat != format || session.Options.UsesCustomFrameRatio)
        {
            _ = session.SelectFrameFormat(format.Value);
        }
    }

    private JsonObject Status(ScanSessionController session)
    {
        ScannerPluginCapabilities? can = session.Capabilities;
        ScanOptions options = session.Options;
        string message = workspace.Message;
        return AgentJson.Fields(
            ("plugin_installed", session.Plugins.Count > 0),
            ("plugin_approved", session.Plugins.Count > session.PluginsRequiringApproval.Count),
            ("devices", AgentJson.Array(session.Devices.Select(
                device => AgentJson.Fields(("id", device.Id), ("name", device.DisplayName))))),
            ("device", session.SelectedDevice?.Id),
            ("can", can is null ? null : AgentJson.Fields(
                ("preview", can.SupportsPreview),
                ("infrared", can.SupportsInfrared),
                ("flatbed_batch", session.UsesFlatbedRegionWorkflow),
                ("dpi", Integers(session.Resolutions)),
                ("bits", Integers(session.BitDepths)),
                ("color_modes", AgentJson.Array(session.ColorModes.Select(Lower))),
                ("frame_formats", AgentJson.Array(FrameFormats
                    .Where(item => session.AvailableFrameFormats.Contains(item.Item2)).Select(item => item.Item1))))),
            ("setup", can is null ? null : AgentJson.Fields(
                ("film_type", AgentDevelopNames.Name(AgentDevelopNames.FilmTypes, options.FilmType)),
                ("frame_format", options.UsesCustomFrameRatio
                    ? FormattableString.Invariant($"{session.FrameSize.AcrossMm}x{session.FrameSize.AlongMm}")
                    : AgentDevelopNames.Name(FrameFormats, options.FrameFormat)),
                ("dpi", options.ResolutionDpi),
                ("bits", options.BitDepth),
                ("color_mode", Lower(options.ColorMode)),
                ("infrared", options.Infrared),
                ("folder_name", options.FolderName))),
            ("frames", session.UsesFlatbedRegionWorkflow
                ? AgentJson.Rounded(AgentJson.Array(session.Regions.Select(region => AgentJson.Fields(
                    ("area", AgentJson.Numbers(region.UnitX, region.UnitY, region.UnitWidth, region.UnitHeight)),
                    ("angle", region.StraightenAngle == 0 ? null : region.StraightenAngle)))))
                : null),
            ("preview_photo", session.PreviewFrameId is { } preview ? AgentPhotoIndex.Reference(preview) : null),
            ("scanning", scanner.IsRunning),
            ("error", scanner.IsRunning ? null : session.LastFailureDetail),
            ("status_bar", message.Length == 0 ? null : message));
    }

    private static JsonArray Integers(IEnumerable<int> values) =>
        AgentJson.Array(values.Select(value => (JsonNode?)value));
}
