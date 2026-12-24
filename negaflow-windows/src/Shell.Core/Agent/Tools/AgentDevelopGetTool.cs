using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>사진의 현재 현상 설정. 기본값은 빼고 줍니다.</summary>
internal sealed class AgentDevelopGetTool(AgentPhotoIndex photos) : IAgentTool
{
    private const int MaximumPhotos = 40;

    public string Name => "develop_get";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Read;

    public Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        IReadOnlyList<LibraryFrameSnapshot> frames = photos.Resolve(arguments);
        if (frames.Count > MaximumPhotos)
        {
            throw new AgentToolException($"ask for at most {MaximumPhotos} photos at once");
        }
        return Task.FromResult(new AgentReply(AgentJson.Array(
            frames.Select(frame => (JsonNode?)Settings(frame, full: frames.Count == 1)))));
    }

    private static JsonObject Settings(LibraryFrameSnapshot photo, bool full) => AgentJson.Fields(
        ("id", AgentPhotoIndex.Reference(photo.Id)),
        ("process", AgentDevelopNames.Text(AgentDevelopNames.Process(photo))),
        ("target", AgentDevelopNames.Text(photo.DevelopTarget)),
        ("profile", photo.Base.ScannerProfileId),
        ("look", photo.LookPresetId == "neutral" ? null : photo.LookPresetId),
        ("film_look", photo.Route.FilmEmulation == FilmEmulation.None
            ? null
            : FilmEmulationNames.Text(photo.Route.FilmEmulation)),
        ("input_gamma", photo.InputGamma.Value),
        ("film_base", AgentJson.Fields(
            ("mode", AgentDevelopNames.Text(photo.Base.Mode)),
            ("film_stock", photo.Base.FilmStockDminId),
            ("light_source", photo.Base.LightSourceProfileId))),
        ("settings", AgentDevelopFields.Changes(photo)),
        ("transform", AgentTransformTool.Describe(photo.ImageTransform)),
        ("local_adjustments", photo.LocalDodgeBurn.Count == 0
            ? null
            : full
                ? AgentJson.Array(photo.LocalDodgeBurn.Select(item => (JsonNode?)AgentLocalAdjustTool.Describe(item)))
                : photo.LocalDodgeBurn.Count),
        ("defect_layers", full && photo.DefectRecipe is { Items.Count: > 0 } recipe
            ? AgentJson.Array(recipe.Items.Select(item => (JsonNode?)AgentGrainMendTool.Describe(item)))
            : null),
        ("snapshots", full && photo.Versions.Count > 0
            ? AgentJson.Array(photo.Versions.Select(version => version.Name))
            : null));
}
