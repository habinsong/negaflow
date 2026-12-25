using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>닷징·버닝 부분 보정. 좌표는 지금 화면에 보이는 사진 기준입니다.</summary>
internal sealed class AgentLocalAdjustTool(
    LibraryHostService library,
    AgentPhotoIndex photos,
    AgentRendering rendering,
    AgentPhotoReport report) : IAgentTool
{
    private enum Action { Add, Update, Remove, Clear }

    private static readonly (string, Action)[] Actions =
        [("add", Action.Add), ("update", Action.Update), ("remove", Action.Remove), ("clear", Action.Clear)];

    private static readonly (string, LocalDodgeBurnMode)[] Modes =
        [("dodge", LocalDodgeBurnMode.Dodge), ("burn", LocalDodgeBurnMode.Burn)];

    private static readonly (string, LocalDodgeBurnMaskKind)[] Kinds =
        [.. Enum.GetValues<LocalDodgeBurnMaskKind>().Select(kind => (AgentJson.Name(kind), kind))];

    public string Name => "local_adjust";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Change;

    public IReadOnlyList<LibraryFrameSnapshot> AffectedPhotos(AgentArguments arguments) => [photos.One(arguments)];

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        LibraryFrameSnapshot photo = photos.One(arguments);
        double? amount = arguments.Double("amount", 0, 1);
        LocalDodgeBurnMode? mode = arguments.Choice("mode", Modes);
        IReadOnlyList<LocalDodgeBurnAdjustment> items = photo.LocalDodgeBurn;
        items = (arguments.Choice("action", Actions) ?? Action.Add) switch
        {
            Action.Add => LocalAdjustmentEditing.Add(items, new LocalDodgeBurnAdjustment(
                Guid.NewGuid(), Needed(mode, "mode"), Needed(amount, "amount"), IsEnabled: true,
                Mask(arguments, photo) ?? throw new AgentToolException("mask is required"))),
            Action.Update => LocalAdjustmentEditing.Update(items, Find(arguments, items), item => item with
            {
                Mode = mode ?? item.Mode,
                Amount = amount ?? item.Amount,
                IsEnabled = arguments.Bool("enabled") ?? item.IsEnabled,
                Mask = Mask(arguments, photo) ?? item.Mask,
            }),
            Action.Remove => LocalAdjustmentEditing.Remove(items, Find(arguments, items)),
            _ => [],
        };
        AgentDevelopEdit.Apply(library, [photo], current => current with { LocalDodgeBurn = items });
        rendering.Queue([photo]);
        return await report.ReplyAsync([photo], new JsonObject
        {
            ["local_adjustments"] = AgentJson.Array(items.Select(item => (JsonNode?)Describe(item))),
        }, cancellationToken);
    }

    private static T Needed<T>(T? value, string name) where T : struct =>
        value ?? throw new AgentToolException($"{name} is required");

    private static Guid Find(AgentArguments arguments, IReadOnlyList<LocalDodgeBurnAdjustment> items) =>
        AgentPhotoIndex.Match(
            arguments.String("adjustment"), items, item => item.Id.ToString("D"), _ => string.Empty, "adjustment").Id;

    private static LocalDodgeBurnMask? Mask(AgentArguments arguments, LibraryFrameSnapshot photo)
    {
        if (!arguments.Has("mask"))
        {
            return null;
        }
        AgentArguments mask = new(arguments["mask"]);
        double feather = Needed(mask.Double("feather", 0, 1), "mask.feather");
        LocalDodgeBurnPoint Source((double X, double Y) point) =>
            LocalAdjustmentPointMapper.ToSource(photo, new LocalDodgeBurnPoint(point.X, point.Y))
                ?? throw new AgentToolException("the photo has no readable size yet");
        LocalDodgeBurnPoint[] Points() => mask["points"] is JsonArray values
            ? [.. values.Select(value => Source(AgentArguments.Point(value, "points")))]
            : [];
        switch (mask.Choice("kind", Kinds))
        {
            case LocalDodgeBurnMaskKind.Radial:
                return LocalDodgeBurnMask.Radial(
                    Source(mask.Point("center") ?? throw new AgentToolException("mask.center is required")),
                    Needed(mask.Double("radius", 0.01, 1), "mask.radius"),
                    feather);
            case LocalDodgeBurnMaskKind.Linear:
                return mask.Point("start") is { } start && mask.Point("end") is { } end
                    ? LocalDodgeBurnMask.Linear(Source(start), Source(end), feather)
                    : throw new AgentToolException("mask.start and mask.end are required");
            case LocalDodgeBurnMaskKind.Polygon:
                LocalDodgeBurnPoint[] corners = Points();
                return corners.Length >= 3
                    ? LocalDodgeBurnMask.Polygon(corners, feather)
                    : throw new AgentToolException("mask.points needs at least 3 points");
            case LocalDodgeBurnMaskKind.Brush:
                LocalDodgeBurnPoint[] line = Points();
                return line.Length > 0
                    ? LocalDodgeBurnMask.Brush(
                        [new LocalDodgeBurnStroke(line, Needed(mask.Double("thickness", 0.002, 1), "mask.thickness"), feather)])
                    : throw new AgentToolException("mask.points is required");
            default:
                throw new AgentToolException("mask.kind is required");
        }
    }

    internal static JsonNode? Describe(LocalDodgeBurnAdjustment item) => AgentJson.Rounded(AgentJson.Fields(
        ("id", AgentPhotoIndex.Reference(item.Id.ToString("D"))),
        ("mode", AgentJson.Name(item.Mode)),
        ("amount", item.Amount),
        ("enabled", item.IsEnabled ? null : JsonValue.Create(false)),
        ("mask", AgentJson.Name(item.Mask.Kind))));
}
