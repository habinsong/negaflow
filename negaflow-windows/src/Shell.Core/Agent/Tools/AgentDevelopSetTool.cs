using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>사진 여러 장에 현상 설정을 한 번에 적용합니다. 되돌리기 한 단계로 묶입니다.</summary>
internal sealed class AgentDevelopSetTool(
    LibraryHostService library,
    AgentPhotoIndex photos,
    AgentRendering rendering) : IAgentTool
{
    private const string None = "none";

    private readonly DevelopInputEditor inputs = new(library);

    public string Name => "develop_set";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Change;

    public IReadOnlyList<LibraryFrameSnapshot> AffectedPhotos(AgentArguments arguments) => photos.Resolve(arguments);

    private sealed record Change
    {
        public DevelopmentProcess? Process { get; init; }
        public DevelopTarget? Target { get; init; }
        public string? Profile { get; init; }
        public string? Look { get; init; }
        public FilmEmulation? FilmLook { get; init; }
        public string? FilmStock { get; init; }
        public string? LightSource { get; init; }
        public BaseEstimationMode? BaseMode { get; init; }
        public JsonObject? Settings { get; init; }
        public Dictionary<string, double> Offsets { get; init; } = new(StringComparer.Ordinal);
    }

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        IReadOnlyList<LibraryFrameSnapshot> frames = photos.Resolve(arguments);
        Change change = Parse(arguments);
        InputGammaInterpretation? gamma = InputGamma(arguments["input_gamma"]);
        AgentDevelopEdit.Apply(library, frames, photo => Result(change, photo));
        if (gamma is { } chosen)
        {
            await SetInputGammaAsync(chosen, frames, cancellationToken);
        }
        bool isQueued = await rendering.RenderAsync(frames, cancellationToken);
        LibraryFrameSnapshot[] current = rendering.Current(frames);
        return new AgentReply(AgentJson.Fields(
            ("photos", frames.Count),
            ("rendering", AgentJson.Flag(isQueued)),
            ("settings", current.Length == 1 ? AgentDevelopFields.Changes(current[0]) : null)));
    }

    private static Change Parse(AgentArguments arguments)
    {
        string? profile = Known(
            arguments, "profile", "profiles", id => id == None || BundledFilmBaseOptions.IsKnownScannerProfile(id));
        string? filmStock = Known(
            arguments, "film_stock", "film_stocks", id => id == None || BundledFilmBaseOptions.IsKnownFilmStock(id));
        string? light = Known(
            arguments, "light_source", "light_sources",
            id => id == "neutral" || BundledFilmBaseOptions.IsKnownLightSource(id));
        string? look = null;
        if (arguments.OptionalString("look") is { } lookName)
        {
            look = LookPresetLibrary.All.FirstOrDefault(preset => preset.Id == lookName || preset.Name == lookName)?.Id
                ?? throw new AgentToolException($"unknown look {lookName}; see develop_options topics looks");
        }
        Dictionary<string, double> offsets = new(StringComparer.Ordinal);
        foreach ((string key, JsonNode? value) in arguments["adjust"] as JsonObject ?? [])
        {
            offsets[key] = AgentDevelopFields.Number(key) is not null &&
                AgentJson.Number(value) is { } number && double.IsFinite(number)
                    ? number
                    : throw new AgentToolException($"adjust.{key} is not a numeric setting");
        }
        return new Change
        {
            Process = arguments.Choice("process", AgentDevelopNames.Processes),
            Target = arguments.Choice("target", AgentDevelopNames.Targets),
            Profile = profile,
            Look = look,
            FilmLook = arguments.Choice("film_look", AgentDevelopNames.FilmLooks),
            FilmStock = filmStock,
            LightSource = light,
            BaseMode = arguments.Choice("film_base", AgentDevelopNames.BaseModes),
            Settings = arguments["set"] is { } set ? AgentDevelopFields.Validated(set) : null,
            Offsets = offsets,
        };
    }

    private static string? Known(AgentArguments arguments, string key, string topic, Func<string, bool> isKnown) =>
        arguments.OptionalString(key) is not { } id
            ? null
            : isKnown(id)
                ? id
                : throw new AgentToolException($"unknown {key} {id}; see develop_options topics {topic}");

    private static LibraryFrameSnapshot Result(Change change, LibraryFrameSnapshot photo)
    {
        if (change.Process is { } process)
        {
            DevelopRouteSelection route = DevelopRouteSelection.FromProcess(
                process, photo.Route.FilmEmulation, photo.Route.FilmEmulationIntensity);
            photo = photo with
            {
                Route = photo.Route with
                {
                    SourceSignalKind = route.SourceSignalKind,
                    FilmType = route.FilmType,
                    DevelopmentProcess = process,
                },
            };
        }
        if (change.Target is { } target)
        {
            photo = photo with { DevelopTarget = target };
        }
        photo = WithProfile(change, photo);
        if (change.FilmLook is { } film)
        {
            photo = photo with { Route = photo.Route with { FilmEmulation = film } };
        }
        if (change.Look is { } look)
        {
            photo = photo with { LookPresetId = look };
        }
        photo = WithBase(change, photo);
        if (change.Settings is { } settings)
        {
            photo = AgentDevelopFields.Merge(settings, photo);
        }
        return AgentDevelopFields.Offset(change.Offsets, photo);
    }

    /// <summary>화면에서 타깃·프로세스를 바꿀 때와 같은 규칙. 스캐너 타깃은 프로파일을 쓰지 않습니다.</summary>
    private static LibraryFrameSnapshot WithProfile(Change change, LibraryFrameSnapshot photo)
    {
        string? wanted = change.Profile is null ? photo.Base.ScannerProfileId
            : change.Profile == None ? null
            : change.Profile;
        string? usable = DevelopTargets.ProfileAfterTargetChange(photo.DevelopTarget, photo.Route.FilmType, wanted);
        if (change.Profile is { } asked && asked != None && usable != asked)
        {
            throw new AgentToolException(
                $"profile {asked} does not match target {AgentDevelopNames.Text(photo.DevelopTarget)} and this process");
        }
        return photo with { Base = photo.Base with { ScannerProfileId = usable } };
    }

    private static LibraryFrameSnapshot WithBase(Change change, LibraryFrameSnapshot photo)
    {
        BaseRecipe recipe = photo.Base;
        if (change.FilmStock == None)
        {
            recipe = recipe with
            {
                FilmStockDminId = null,
                Mode = recipe.Mode == BaseEstimationMode.Preset ? BaseEstimationMode.Auto : recipe.Mode,
            };
        }
        else if (change.FilmStock is { } stock)
        {
            recipe = recipe with { FilmStockDminId = stock, Mode = BaseEstimationMode.Preset };
        }
        if (change.LightSource is { } light)
        {
            recipe = recipe with { LightSourceProfileId = light == "neutral" ? null : light };
        }
        if (change.BaseMode is { } mode)
        {
            if (mode == BaseEstimationMode.Manual && photo.ManualBase is null)
            {
                throw new AgentToolException("pick a film base first with develop_action pick_film_base");
            }
            if (mode == BaseEstimationMode.Preset && recipe.FilmStockDminId is null)
            {
                throw new AgentToolException("film_stock is required");
            }
            recipe = recipe with { Mode = mode };
        }
        return photo with { Base = recipe };
    }

    private static InputGammaInterpretation? InputGamma(JsonNode? value) => value switch
    {
        null => null,
        _ when AgentJson.String(value) == "auto" => InputGammaInterpretation.Automatic,
        _ when AgentJson.Number(value) is { } number && InputGammaInterpretation.IsValidPower(number) =>
            InputGammaInterpretation.Power(number),
        _ => throw new AgentToolException("input_gamma must be \"auto\" or a number between 0.1 and 4"),
    };

    private async Task SetInputGammaAsync(
        InputGammaInterpretation gamma,
        IReadOnlyList<LibraryFrameSnapshot> frames,
        CancellationToken cancellationToken)
    {
        foreach (LibraryFrameSnapshot frame in rendering.Current(frames))
        {
            AgentDevelopEdit.Check(await inputs.SetAsync(
                frame, gamma, () => rendering.Current([frame]).FirstOrDefault(), cancellationToken));
        }
    }
}
