using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>사진마다 제 현상 값을 넣고 바뀐 사진을 돌려줍니다. 여러 장이어도 되돌리기 한 단계로 묶입니다.</summary>
internal sealed class AgentDevelopSetTool(
    LibraryHostService library,
    AgentPhotoIndex photos,
    AgentRendering rendering,
    AgentPhotoReport reporter) : IAgentReportingTool
{
    private const string None = "none";

    private readonly DevelopInputEditor inputs = new(library);

    public string Name => "develop_set";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Change;

    public IReadOnlyList<LibraryFrameSnapshot> AffectedPhotos(AgentArguments arguments)
    {
        string[] names =
        [
            .. arguments.Strings("photos"),
            .. List(arguments, "asks").SelectMany(item => item.Strings("photos")),
            .. List(arguments, "each").SelectMany(item => item.Strings("photo")),
        ];
        return names.Length == 0
            ? throw new AgentToolException("photos, asks or each is required")
            : photos.Resolve(names);
    }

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

    public async Task<AgentReply> RunAsync(
        AgentArguments arguments, Action<JsonObject> report, CancellationToken cancellationToken)
    {
        IReadOnlyList<LibraryFrameSnapshot> frames = AffectedPhotos(arguments);
        Change common = Parse(arguments, new AgentArguments(arguments["same"]));
        Dictionary<string, Change> own = OwnChanges(arguments);
        InputGammaInterpretation? gamma = InputGamma(arguments["input_gamma"]);
        AgentDevelopEdit.Apply(library, frames, photo =>
        {
            LibraryFrameSnapshot shared = Result(common, photo);
            return own.TryGetValue(photo.Id, out Change? change) ? Result(change, shared) : shared;
        });
        if (gamma is { } chosen)
        {
            await SetInputGammaAsync(chosen, frames, cancellationToken);
        }
        rendering.Queue(frames);
        return await reporter.ReplyAsync(frames, [], cancellationToken, report);
    }

    /// <summary>
    /// <c>asks</c> 로 맡긴 사진의 값을 <paramref name="decide"/> 로 받아 넣습니다. 값을 받지 못한 사진은 이유와 함께
    /// <c>missed</c> 로 답합니다.
    /// </summary>
    public async Task<AgentReply> RunAsync(
        AgentArguments arguments,
        Action<JsonObject> report,
        Func<JsonObject, Task<AgentArguments>> decide,
        CancellationToken cancellationToken)
    {
        AgentAsk[] asks = Asks(arguments);
        LibraryFrameSnapshot[] asked = [.. asks.SelectMany(ask => ask.Photos)];
        if (asked.Length == 0)
        {
            return await RunAsync(arguments, report, cancellationToken);
        }
        AgentDecisions decisions = new(reporter, decide);
        (List<AgentArguments> entries, Dictionary<string, string> problems) =
            await decisions.ValuesAsync(asks, report, cancellationToken);
        Dictionary<string, JsonObject> usable = new(StringComparer.Ordinal);
        foreach (AgentArguments entry in entries)
        {
            LibraryFrameSnapshot? photo = null;
            try
            {
                photo = photos.One(entry);
                JsonObject values = new()
                {
                    ["photo"] = AgentPhotoIndex.Reference(photo.Id), ["set"] = entry["set"]?.DeepClone() ?? new JsonObject(),
                };
                _ = Result(Parse(new AgentArguments(null), new AgentArguments(values)), photo);
                usable[photo.Id] = values;
            }
            catch (AgentToolException error)
            {
                if (photo is not null)
                {
                    problems[photo.Id] = error.Message;
                }
            }
        }
        LibraryFrameSnapshot[] missed = [.. asked.Where(photo => !usable.ContainsKey(photo.Id))];
        if (missed.Length == asked.Length)
        {
            throw new AgentToolException(
                $"no photo got values: {problems.Values.Min(StringComparer.Ordinal) ?? "the model named no photo"}; give each");
        }
        JsonObject fields = (JsonObject)arguments.Fields.DeepClone();
        JsonArray each = fields["each"] as JsonArray ?? [];
        fields["each"] = each;
        foreach (LibraryFrameSnapshot photo in asked)
        {
            if (usable.TryGetValue(photo.Id, out JsonObject? values))
            {
                each.Add(values);
            }
        }
        AgentReply reply = await RunAsync(new AgentArguments(fields), report, cancellationToken);
        if (missed.Length > 0)
        {
            reply.Body["missed"] = AgentJson.Array(missed.Select(photo => new JsonObject
            {
                ["photo"] = AgentPhotoIndex.Reference(photo.Id),
                ["reason"] = problems.GetValueOrDefault(photo.Id) ?? "no values",
            }));
        }
        return reply;
    }

    private static AgentArguments[] List(AgentArguments arguments, string key) => arguments[key] switch
    {
        null => [],
        JsonArray items => [.. items.Select(item => new AgentArguments(item))],
        _ => throw new AgentToolException($"{key} must be a list"),
    };

    /// <summary>같은 말을 들을 사진끼리 묶습니다. 여러 번 이름이 오른 사진은 마지막 말만 듣습니다.</summary>
    private AgentAsk[] Asks(AgentArguments arguments)
    {
        HashSet<string> own = [.. List(arguments, "each").Select(item => photos.One(item).Id)];
        return
        [
            .. List(arguments, "asks")
                .Select(item => (Text: item.String("ask"), Photos: photos.Resolve(item)))
                .SelectMany(ask => ask.Photos.Select(photo => (Photo: photo, ask.Text)))
                .Where(row => !own.Contains(row.Photo.Id))
                .GroupBy(row => row.Photo.Id, StringComparer.Ordinal)
                .GroupBy(rows => rows.Last().Text, rows => rows.Last().Photo, StringComparer.Ordinal)
                .Select(group => new AgentAsk(group.Key, [.. group])),
        ];
    }

    /// <summary>사진마다 따로 넣을 값. 함께 넣는 값 다음에 적용합니다.</summary>
    private Dictionary<string, Change> OwnChanges(AgentArguments arguments)
    {
        Dictionary<string, Change> result = new(StringComparer.Ordinal);
        foreach (AgentArguments item in List(arguments, "each"))
        {
            LibraryFrameSnapshot photo = photos.One(item);
            if (!result.TryAdd(photo.Id, Parse(new AgentArguments(null), item)))
            {
                throw new AgentToolException($"photo {AgentPhotoIndex.Reference(photo.Id)} is in each twice");
            }
        }
        return result;
    }

    private static Change Parse(AgentArguments arguments, AgentArguments sliders)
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
        foreach ((string key, JsonNode? value) in sliders["adjust"] as JsonObject ?? [])
        {
            if (AgentDevelopFields.Number(key) is not { } field ||
                AgentJson.Number(value) is not { } number || !double.IsFinite(number))
            {
                throw new AgentToolException($"adjust.{key} is not a numeric setting");
            }
            if (Math.Abs(number) > field.Maximum - field.Minimum)
            {
                throw new AgentToolException(FormattableString.Invariant(
                    $"adjust.{key} is too large; {key} goes from {field.Minimum} to {field.Maximum}"));
            }
            offsets[key] = number;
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
            Settings = sliders["set"] is { } set ? AgentDevelopFields.Validated(set) : null,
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
