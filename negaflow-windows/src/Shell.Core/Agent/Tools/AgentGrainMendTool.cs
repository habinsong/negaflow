using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>GrainMend 결함 제거. 자동·가이드·IR·브러시·복제 도장과 레이어 관리.</summary>
internal sealed class AgentGrainMendTool(
    LibraryHostService library,
    AgentPhotoIndex photos,
    AgentRendering rendering,
    AgentDefectDetector detector) : IAgentTool
{
    private enum Action { Auto, Region, Infrared, Brush, Clone, Layer, Clear }

    private static readonly (string, Action)[] Actions =
        [.. Enum.GetValues<Action>().Select(action => (AgentJson.Name(action), action))];

    internal static readonly (string Name, DefectClassification Value)[] Classes =
        [.. Enum.GetValues<DefectClassification>().Select(kind => (AgentJson.Name(kind), kind))];

    private readonly DevelopDefectEditor editor = new(library);

    public string Name => "grainmend";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Change;

    public IReadOnlyList<LibraryFrameSnapshot> AffectedPhotos(AgentArguments arguments) => photos.Resolve(arguments);

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        Action action = arguments.Choice("action", Actions) ?? throw new AgentToolException("action is required");
        IReadOnlyList<LibraryFrameSnapshot> frames = photos.Resolve(arguments);
        DefectClassification[] skip = [.. arguments.Choices("skip", Classes)];
        JsonObject removed = [];
        foreach (LibraryFrameSnapshot frame in frames)
        {
            cancellationToken.ThrowIfCancellationRequested();
            switch (action)
            {
                case Action.Auto:
                    removed[AgentPhotoIndex.Reference(frame.Id)] = await detector.DetectAsync(
                        frame, new DefectRect(0, 0, 1, 1), automatic: true, arguments.Double("sensitivity", 0, 1),
                        arguments.Bool("micro_specks") ?? true, skip, cancellationToken);
                    break;
                case Action.Region:
                    AgentRect area = arguments.Rect("area") ?? throw new AgentToolException("area is required");
                    if (!DevelopDefectEditor.TryMapDisplayRectToRaw(
                            frame, new DefectRect(area.X, area.Y, area.Width, area.Height), out DefectRect raw))
                    {
                        throw new AgentToolException("area is outside the photo");
                    }
                    removed[AgentPhotoIndex.Reference(frame.Id)] = await detector.DetectAsync(
                        frame, raw, automatic: false, arguments.Double("sensitivity", 0, 1),
                        arguments.Bool("micro_specks") ?? true, skip, cancellationToken);
                    break;
                case Action.Infrared:
                    await InfraredAsync(frame);
                    break;
                case Action.Brush:
                    Brush(frame, arguments);
                    break;
                case Action.Clone:
                    Clone(frame, arguments);
                    break;
                case Action.Layer:
                    Layer(frame, arguments);
                    break;
                case Action.Clear:
                    Check(editor.ReplaceItems(frame, _ => [], LibraryDefectHistoryMode.Exact));
                    break;
            }
        }
        rendering.Queue(frames);
        await rendering.WaitUntilRenderedAsync(frames, AgentPhotoReport.RenderingWait, report: null, cancellationToken);
        LibraryFrameSnapshot[] current = rendering.Current(frames);
        return new AgentReply(AgentJson.Fields(
            ("photos", frames.Count),
            ("removed", removed.Count == 0 ? null : removed),
            ("layers", current.Length == 1
                ? AgentJson.Array((current[0].DefectRecipe?.Items ?? []).Select(item => (JsonNode?)Describe(item)))
                : null)));
    }

    private async Task InfraredAsync(LibraryFrameSnapshot frame)
    {
        string reference = AgentPhotoIndex.Reference(frame.Id);
        if (string.IsNullOrEmpty(frame.InfraredPath))
        {
            throw new AgentToolException($"{reference} has no infrared scan");
        }
        if (DevelopDefectEditor.HasEdits(frame, DefectEditKind.Infrared))
        {
            return;
        }
        if (!InfraredFilmCompatibilityRules.AllowsAutomaticCorrection(frame.Route.FilmType))
        {
            throw new AgentToolException("infrared cleaning does not work on this film type");
        }
        InfraredDefectApplyStatus status = await library.CleanInfraredAsync(frame.Id);
        if (status is not (InfraredDefectApplyStatus.Applied or InfraredDefectApplyStatus.AlreadyApplied or
            InfraredDefectApplyStatus.NoDefects))
        {
            throw new AgentToolException($"infrared cleaning failed on {reference} ({status})");
        }
    }

    private void Brush(LibraryFrameSnapshot frame, AgentArguments arguments)
    {
        DefectPoint[][] strokes = [.. Lines(arguments).Where(line => line.Length > 0)];
        if (strokes.Length == 0)
        {
            throw new AgentToolException("strokes is required: a list of point lists");
        }
        double thickness = Needed(arguments, "thickness", 0.001, 0.2);
        Check(editor.AddBrushStrokes(frame, [.. strokes.Select(points => new DefectStroke(points, thickness))]));
    }

    private void Clone(LibraryFrameSnapshot frame, AgentArguments arguments)
    {
        (double X, double Y) source = arguments.Point("source") ?? throw new AgentToolException("source is required");
        DefectPoint[] line = Lines(arguments).FirstOrDefault() ?? [];
        if (line.Length == 0)
        {
            throw new AgentToolException("strokes is required: one list of points");
        }
        if (frame.SourceMetadata is not { } size || AgentDevelopEdit.SourcePoint(frame, source) is null)
        {
            throw new AgentToolException("source is outside the photo");
        }
        double thickness = Needed(arguments, "thickness", 0.001, 0.2);
        Check(editor.AddCloneStroke(
            frame, line, new DefectPoint(source.X, source.Y), alignedRawOffset: null, out _,
            thickness * Math.Min(size.PixelWidth, size.PixelHeight),
            Needed(arguments, "hardness", 0, 1),
            DevelopPanelState.MinimumCloneDiameterPixels, DevelopPanelState.MaximumCloneDiameterPixels));
    }

    private static double Needed(AgentArguments arguments, string name, double minimum, double maximum) =>
        arguments.Double(name, minimum, maximum) ?? throw new AgentToolException($"{name} is required");

    private void Layer(LibraryFrameSnapshot frame, AgentArguments arguments)
    {
        Guid id = AgentPhotoIndex.Match(
            arguments.String("layer"), frame.DefectRecipe?.Items ?? [], item => item.Id.ToString("D"),
            _ => string.Empty, "layer").Id;
        if (arguments.Bool("remove") == true)
        {
            Check(editor.ReplaceItems(
                frame, recipe => [.. recipe.Items.Where(item => item.Id != id)], LibraryDefectHistoryMode.Exact));
            return;
        }
        bool? isEnabled = arguments.Bool("enabled");
        double? strength = arguments.Double("strength", 0.1, 1);
        Check(editor.ReplaceItems(frame, recipe => [.. recipe.Items.Select(item => item.Id != id ? item : item with
        {
            Enabled = isEnabled ?? item.Enabled,
            Strength = strength ?? item.Strength,
        })]));
    }

    private static IEnumerable<DefectPoint[]> Lines(AgentArguments arguments) =>
        (arguments["strokes"] as JsonArray ?? []).Select(stroke => (stroke as JsonArray ?? []).Select(value =>
        {
            (double x, double y) = AgentArguments.Point(value, "strokes");
            return new DefectPoint(x, y);
        }).ToArray());

    private static void Check(DevelopDefectEditResult result) => AgentDevelopEdit.Check(result.Error);

    internal static JsonNode? Describe(DefectEditItem item) => AgentJson.Rounded(AgentJson.Fields(
        ("id", AgentPhotoIndex.Reference(item.Id.ToString("D"))),
        ("name", Title(item.Label)),
        ("enabled", item.Enabled ? null : JsonValue.Create(false)),
        ("strength", item.Strength == 1 ? null : item.Strength)));

    private static string Title(DefectEditLabel label) => label.Kind switch
    {
        DefectEditLabelKind.Automatic => $"GrainMend · Auto · {label.Value} defects",
        DefectEditLabelKind.Guided => $"GrainMend · Guided · {label.Value} regions",
        DefectEditLabelKind.Brush => $"GrainMend · Brush · {label.Value} strokes",
        DefectEditLabelKind.Clone => $"Clone stamp {label.Value}px",
        DefectEditLabelKind.Infrared => $"GrainMend · IR · {label.Value} defects",
        _ => label.Kind.ToString(),
    };
}
