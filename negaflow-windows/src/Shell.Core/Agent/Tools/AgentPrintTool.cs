using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using Negaflow.Shell.Print;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>인화 탭의 용지·배치·워터마크·시안 설정과 인화 내보내기.</summary>
internal sealed class AgentPrintTool(
    AgentPhotoIndex photos,
    IAgentPreferences preferences,
    IAgentWorkspace workspace,
    IAgentExporter exporter) : IAgentTool
{
    private enum Action { Settings, Options, Export, QuickExport, SaveTemplate, ApplyTemplate, DeleteTemplate }

    private static readonly (string, Action)[] Actions =
    [
        ("settings", Action.Settings), ("options", Action.Options), ("export", Action.Export),
        ("quick_export", Action.QuickExport), ("save_template", Action.SaveTemplate),
        ("apply_template", Action.ApplyTemplate), ("delete_template", Action.DeleteTemplate),
    ];

    private static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase, allowIntegerValues: false) },
    };

    /// <summary>도구가 쓰는 이름과 앱 설정의 이름.</summary>
    private static readonly (string Tool, string App)[] Page =
    [
        ("paper_size", "paperSize"), ("orientation", "orientation"), ("margin_mm", "marginMm"),
        ("layout", "layoutMode"), ("sheet_color", "sheetBackground"), ("paper_surface", "paperSurface"),
        ("rulers", "showsRulers"), ("ruler_unit", "rulerUnit"), ("output_process", "outputProcess"),
        ("c_print_lab", "cPrintLabName"), ("c_print_paper", "cPrintPaperName"),
        ("c_print_profile", "cPrintProofProfilePath"), ("c_print_preview", "cPrintPreviewEnabled"),
        ("c_print_paper_simulation", "cPrintPaperSimulationEnabled"), ("watermark", "watermark"),
    ];

    private static readonly (string Tool, string App)[] Package =
    [
        ("contactRows", "contactRows"), ("contactColumns", "contactColumns"),
        ("horizontalSpacingMM", "horizontalSpacingMm"), ("verticalSpacingMM", "verticalSpacingMm"),
        ("contentMode", "contentMode"), ("rotateToFit", "rotateToFit"),
        ("repeatOnePhotoPerPage", "repeatOnePhotoPerPage"),
        ("normalizesSourceOrientation", "normalizesSourceOrientation"), ("pictureTemplate", "pictureTemplate"),
        ("customItems", "customItems"), ("captionMode", "captionMode"), ("captionFontName", "captionFontName"),
        ("captionAlignment", "captionAlignment"), ("customCaptions", "customCaptions"),
        ("captionHeightMM", "captionHeightMm"), ("showsCropMarks", "showsCropMarks"),
        ("cropMarkLengthMM", "cropMarkLengthMm"),
    ];

    /// <summary>계산해서 나오는 값이라 고칠 수 없는 이름. 답에서 뺍니다.</summary>
    private static readonly string[] Derived = ["isValid", "logoPng", "minX", "minY", "maxX", "maxY"];

    public string Name => "print";

    public AgentToolEffect EffectOf(AgentArguments arguments) => arguments.OptionalString("action") switch
    {
        "options" => AgentToolEffect.Read,
        "settings" when !arguments.Has("set") => AgentToolEffect.Read,
        _ => AgentToolEffect.Change,
    };

    public Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken) =>
        Task.FromResult(new AgentReply(Run(arguments)));

    private JsonNode Run(AgentArguments arguments)
    {
        Action action = arguments.Choice("action", Actions) ?? throw new AgentToolException("action is required");
        if (action == Action.ApplyTemplate)
        {
            PrintLayoutTemplate template = Template(arguments);
            preferences.UpdatePrint(template.Settings.ApplyTo);
        }
        if (arguments["set"] is { } change)
        {
            PrintPreferences next = Merge(preferences.Current.Print, change);
            preferences.UpdatePrint(_ => next);
        }
        switch (action)
        {
            case Action.Settings or Action.ApplyTemplate:
                return AgentJson.Rounded(Describe(preferences.Current.Print))!;
            case Action.Options:
                return Options();
            case Action.Export or Action.QuickExport:
                return AgentExportStart.Run(
                    photos.Resolve(arguments), workspace, exporter,
                    AgentExportOrder.From(preferences.Current, printLayout: true, quick: action == Action.QuickExport));
            case Action.SaveTemplate when !preferences.SavePrintTemplate(arguments.String("template")):
                throw new AgentToolException("the template could not be saved; the name may already be used");
            case Action.DeleteTemplate when !preferences.DeletePrintTemplate(Template(arguments).Id):
                throw new AgentToolException("the template could not be deleted");
            default:
                return AgentReply.Done.Body;
        }
    }

    private PrintLayoutTemplate Template(AgentArguments arguments) => AgentPhotoIndex.Match(
        arguments.String("template"), preferences.PrintTemplates,
        template => template.Id.ToString("D"), template => template.Name, "template");

    internal static JsonObject Describe(PrintPreferences print)
    {
        JsonObject app = Plain(print);
        JsonObject result = Renamed(app, Page);
        result["package"] = Renamed(app, Package);
        return result;
    }

    private static JsonObject Renamed(JsonObject app, IEnumerable<(string Tool, string App)> names)
    {
        JsonObject result = [];
        foreach ((string tool, string key) in names)
        {
            result[tool] = app[key]?.DeepClone();
        }
        return result;
    }

    private static JsonObject Plain(PrintPreferences print)
    {
        JsonObject app = (JsonObject)JsonSerializer.SerializeToNode(print, Json)!;
        Strip(app);
        return app;
    }

    private static void Strip(JsonNode? node)
    {
        switch (node)
        {
            case JsonObject fields:
                foreach (string key in Derived)
                {
                    fields.Remove(key);
                }
                foreach ((_, JsonNode? value) in fields)
                {
                    Strip(value);
                }
                break;
            case JsonArray items:
                foreach (JsonNode? item in items)
                {
                    Strip(item);
                }
                break;
        }
    }

    /// <summary>바꿀 칸만 겹친 새 설정. 앱이 받아들이지 않는 값이면 어느 칸인지 알립니다.</summary>
    internal static PrintPreferences Merge(PrintPreferences print, JsonNode change)
    {
        if (change is not JsonObject fields)
        {
            throw new AgentToolException("set must be an object");
        }
        JsonObject app = Plain(print);
        List<(string Shown, string App)> changed = [];
        foreach ((string key, JsonNode? value) in fields)
        {
            if (key == "package" && value is JsonObject package)
            {
                foreach ((string name, JsonNode? item) in package)
                {
                    Overlay(app, Find(Package, name, "package."), item, changed, "package." + name);
                }
            }
            else if (key == "perforation")
            {
                throw new AgentToolException("negaflow for Windows prints no perforations; leave out perforation");
            }
            else
            {
                Overlay(app, Find(Page, key, string.Empty), value, changed, key);
            }
        }
        if (fields["c_print_profile"] is { } profile)
        {
            string path = AgentProfiles.Usable(AgentJson.String(profile) ?? string.Empty);
            app["cPrintProofProfilePath"] = path;
            app["cPrintProofProfileName"] = Path.GetFileNameWithoutExtension(path);
        }
        PrintPreferences next;
        try
        {
            next = app.Deserialize<PrintPreferences>(Json)!;
        }
        catch (JsonException error)
        {
            throw new AgentToolException($"a print setting has the wrong value at {error.Path}; see print options");
        }
        PrintPreferences accepted = next.Normalize();
        JsonObject wanted = Plain(next), kept = Plain(accepted);
        string[] refused = [.. changed
            .Where(item => !JsonNode.DeepEquals(wanted[item.App], kept[item.App]))
            .Select(item => item.Shown)];
        return refused.Length == 0
            ? accepted with { Watermark = accepted.Watermark with { LogoPng = print.Watermark.LogoPng } }
            : throw new AgentToolException($"{string.Join(", ", refused)} is outside its allowed range; see print options");
    }

    private static string Find((string Tool, string App)[] names, string key, string prefix)
    {
        foreach ((string tool, string app) in names)
        {
            if (tool == key)
            {
                return app;
            }
        }
        throw new AgentToolException($"unknown print setting {prefix}{key}; see print settings");
    }

    private static void Overlay(
        JsonObject app,
        string key,
        JsonNode? value,
        List<(string Shown, string App)> changed,
        string shown)
    {
        app[key] = AgentJson.Merge(app[key], value)?.DeepClone();
        changed.Add((shown, key));
    }

    private JsonObject Options()
    {
        static JsonArray Names<T>() where T : struct, Enum =>
            AgentJson.Array(Enum.GetValues<T>().Distinct().Select(AgentJson.Name));
        return AgentJson.Fields(
            ("paper_size", Names<PrintPaperSize>()),
            ("orientation", Names<PrintPaperOrientation>()),
            ("layout", Names<PrintLayoutMode>()),
            ("sheet_color", Names<PrintSheetBackground>()),
            ("paper_surface", Names<PrintPaperSurface>()),
            ("ruler_unit", Names<PrintRulerUnit>()),
            ("output_process", Names<PrintOutputProcess>()),
            ("package.contentMode", Names<PrintPackageContentMode>()),
            ("package.pictureTemplate", Names<PrintPicturePackageTemplate>()),
            ("package.captionMode", Names<PrintPackageCaptionMode>()),
            ("package.captionAlignment", Names<PrintPackageCaptionAlignment>()),
            ("watermark.background", Names<PrintWatermarkBackground>()),
            ("watermark.bandHeightRatio", AgentJson.Numbers(
                PrintWatermarkSettings.MinimumBandHeightRatio, PrintWatermarkSettings.MaximumBandHeightRatio)),
            ("watermark.placement", Names<PrintWatermarkPlacement>()),
            ("templates", AgentJson.Array(preferences.PrintTemplates.Select(template => template.Name))));
    }
}
