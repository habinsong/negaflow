using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>현상 프로세스·타깃·프로파일·필름 룩 같은 선택지와 조정값 범위. 앱이 가진 목록을 그대로 줍니다.</summary>
internal sealed class AgentDevelopOptionsTool : IAgentTool
{
    private static readonly (string Name, Func<JsonNode> Value)[] Topics =
    [
        ("processes", () => AgentJson.Array(AgentDevelopNames.Processes.Select(process => process.Name))),
        ("targets", () => Options(AgentDevelopNames.Targets.Select(
            target => (target.Name, DevelopTargets.DisplayName(target.Value))))),
        ("profiles", Profiles),
        ("film_looks", FilmLooks),
        ("film_stocks", () => Options(BundledFilmBaseOptions.FilmStocks
            .Where(stock => stock.Id is not null)
            .Select(stock => (stock.Id!, stock.DisplayName)))),
        ("light_sources", () => Options(BundledFilmBaseOptions.LightSources
            .Select(light => (light.Id ?? "neutral", light.DisplayName)))),
        ("looks", () => Options(LookPresetLibrary.All.Select(look => (look.Id, look.Name)))),
        ("settings", Settings),
    ];

    public string Name => "develop_options";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Read;

    public Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        IReadOnlyList<string> names = arguments.Strings("topics");
        if (names.Count == 0)
        {
            throw new AgentToolException("topics is required");
        }
        JsonObject body = [];
        foreach (string name in names.Distinct(StringComparer.Ordinal))
        {
            int index = Array.FindIndex(Topics, topic => topic.Name == name);
            body[name] = index < 0
                ? throw new AgentToolException($"topics are {string.Join(", ", Topics.Select(topic => topic.Name))}")
                : Topics[index].Value();
        }
        return Task.FromResult(new AgentReply(body));
    }

    private static JsonArray Options(IEnumerable<(string Id, string Name)> options) => AgentJson.Array(
        options.Select(option => (JsonNode?)new JsonObject { ["id"] = option.Id, ["name"] = option.Name }));

    /// <summary>프로파일 이름은 "스캐너__종류__필름" 꼴입니다.</summary>
    private static JsonNode Profiles() => AgentJson.Array(BundledFilmBaseOptions.ScannerProfiles
        .Where(profile => profile.Id is not null)
        .Select(profile =>
        {
            string[] parts = profile.Id!.Split("__");
            return (JsonNode?)AgentJson.Fields(
                ("id", profile.Id),
                ("name", profile.DisplayName),
                ("scanner", parts.Length > 1 ? parts[0] : null),
                ("kind", parts.Length > 1 ? parts[1] : null));
        }));

    private static JsonNode FilmLooks()
    {
        JsonObject kinds = [];
        foreach ((string name, FilmEmulationKind kind) in AgentDevelopNames.FilmLookKinds)
        {
            kinds[name] = Options(FilmEmulationCatalog.Films(kind).Select(
                film => (FilmEmulationNames.Text(film), FilmEmulationCatalog.DisplayName(film))));
        }
        return kinds;
    }

    private static JsonNode Settings()
    {
        JsonObject ranges = [], bands = [];
        foreach (AgentDevelopFields.NumberField field in AgentDevelopFields.Numbers)
        {
            ranges[field.Name] = AgentJson.Numbers(field.Minimum, field.Maximum);
        }
        foreach (string band in AgentDevelopGroups.MixerBands)
        {
            bands[band] = "-1…1";
        }
        return new JsonObject
        {
            ["ranges"] = ranges,
            ["flags"] = AgentJson.Array(AgentDevelopFields.Flags.Select(flag => flag.Name)),
            ["pointCurves"] = new JsonObject
            {
                ["rgb|red|green|blue"] = new JsonArray(
                    new JsonObject { ["x"] = 0, ["y"] = 0 },
                    new JsonObject { ["x"] = 1, ["y"] = 1 }),
            },
            ["colorMixer"] = new JsonObject { ["hue|saturation|luminance"] = bands },
            ["colorGrading"] = new JsonObject
            {
                ["shadows|midtones|highlights"] = new JsonObject
                {
                    ["hue"] = "0…360", ["saturation"] = "0…1", ["luminance"] = "-1…1",
                },
                ["blending"] = "0…1",
                ["balance"] = "-1…1",
            },
            ["calibration"] = new JsonObject { ["redHue|redSat|greenHue|greenSat|blueHue|blueSat"] = "-1…1" },
            ["bwToning"] = new JsonObject
            {
                ["mode"] = AgentJson.Array(Enum.GetValues<BwToningMode>().Select(AgentJson.Name)),
                ["shadowHue|highlightHue"] = "0…360",
                ["strength"] = "0…1",
            },
        };
    }
}
