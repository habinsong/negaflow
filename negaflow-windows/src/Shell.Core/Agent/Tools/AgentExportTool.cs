using System.Text.Json.Nodes;
using Negaflow.Interop;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>내보내기와 빠른 내보내기. 설정은 화면의 내보내기 패널과 같은 값입니다.</summary>
internal sealed class AgentExportTool(
    AgentPhotoIndex photos,
    IAgentPreferences preferences,
    IAgentWorkspace workspace,
    IAgentExporter exporter) : IAgentTool
{
    private enum Action
    {
        Settings, Export, QuickExport, SaveRecipe, ApplyRecipe, DeleteRecipe, Pause, Resume, Cancel, Retry,
    }

    private static readonly (string, Action)[] Actions =
    [
        ("settings", Action.Settings), ("export", Action.Export), ("quick_export", Action.QuickExport),
        ("save_recipe", Action.SaveRecipe), ("apply_recipe", Action.ApplyRecipe), ("delete_recipe", Action.DeleteRecipe),
        ("pause", Action.Pause), ("resume", Action.Resume), ("cancel", Action.Cancel), ("retry", Action.Retry),
    ];

    private static readonly (string, DevelopExportFormat)[] Formats =
    [
        ("jpeg", DevelopExportFormat.Jpeg8), ("png", DevelopExportFormat.Png16),
        ("tiff16", DevelopExportFormat.Tiff16), ("dng", DevelopExportFormat.Dng16),
    ];

    private static readonly (string, DevelopExportFormat)[] QuickFormats = Formats[..2];

    private static readonly (string, ExportColorSpace)[] ColorSpaces =
    [
        ("sRGB", ExportColorSpace.Srgb), ("displayP3", ExportColorSpace.DisplayP3), ("adobeRGB", ExportColorSpace.AdobeRgb),
    ];

    private static readonly (string, DevelopTiffCompression)[] Compressions =
        [("none", DevelopTiffCompression.None), ("deflate", DevelopTiffCompression.Deflate)];

    private static readonly (string, ExportMetadataPolicy)[] MetadataPolicies = Names<ExportMetadataPolicy>();
    private static readonly (string, OutputSharpeningMedium)[] Media = Names<OutputSharpeningMedium>();
    private static readonly (string, SoftProofSimulation)[] Simulations = Names<SoftProofSimulation>();

    public string Name => "export";

    public AgentToolEffect EffectOf(AgentArguments arguments) =>
        arguments.OptionalString("action") == "settings" && !arguments.Has("settings") && !arguments.Has("quick_settings")
            ? AgentToolEffect.Read
            : AgentToolEffect.Change;

    public Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken) =>
        Task.FromResult(new AgentReply(Run(arguments)));

    private JsonNode Run(AgentArguments arguments)
    {
        Action action = arguments.Choice("action", Actions) ?? throw new AgentToolException("action is required");
        if (action is Action.Export or Action.QuickExport)
        {
            CheckOneTimeSettings(arguments, quick: action == Action.QuickExport);
            return AgentExportStart.Run(
                photos.Resolve(arguments), workspace, exporter, Order(arguments, quick: action == Action.QuickExport));
        }
        Keep(arguments, action == Action.ApplyRecipe ? arguments.OptionalString("recipe") : null);
        switch (action)
        {
            case Action.Settings or Action.ApplyRecipe:
                return Settings();
            case Action.SaveRecipe:
                int before = preferences.Current.ExportRecipes.Recipes.Count;
                string name = arguments.String("recipe");
                preferences.UpdateRecipes(recipes => recipes.Save(name, preferences.Current.ResolvedExport));
                if (preferences.Current.ExportRecipes.Recipes.Count <= before)
                {
                    throw new AgentToolException("the recipe could not be saved; the name may already be used");
                }
                return AgentReply.Done.Body;
            case Action.DeleteRecipe:
                ExportRecipe removed = Recipe(arguments.String("recipe"));
                preferences.UpdateRecipes(recipes => recipes.Delete(removed.Id));
                return AgentReply.Done.Body;
            case Action.Retry:
                return exporter.Retry()
                    ? exporter.Status!
                    : throw new AgentToolException("no failed export to retry");
            default:
                throw new AgentToolException("negaflow for Windows cannot pause or cancel a running export");
        }
    }

    private ExportRecipe Recipe(string name) => AgentPhotoIndex.Match(
        name, preferences.Current.ExportRecipes.Recipes, recipe => recipe.Id, recipe => recipe.Name, "recipe");

    /// <summary>함께 보낸 설정이 이번 내보내기에 쓰이는 것인지 봅니다.</summary>
    private static void CheckOneTimeSettings(AgentArguments arguments, bool quick)
    {
        if (quick && (arguments.Has("settings") || arguments.Has("recipe")))
        {
            throw new AgentToolException("quick_export takes quick_settings; settings and recipe belong to export");
        }
        if (!quick && arguments.Has("quick_settings"))
        {
            throw new AgentToolException("export takes settings; quick_settings belongs to quick_export");
        }
        if (new AgentArguments(arguments["settings"]).Has("soft_proof"))
        {
            throw new AgentToolException("soft_proof is an app setting; change it with action settings");
        }
    }

    private AgentExportOrder Order(AgentArguments arguments, bool quick)
    {
        AgentExportOrder order = AgentExportOrder.From(
            preferences.Current, printLayout: arguments.Bool("print_layout") == true, quick);
        ExportSettings settings = arguments.OptionalString("recipe") is { } recipe
            ? Recipe(recipe).ApplyTo(order.Settings)
            : order.Settings;
        AgentArguments values = new(arguments["settings"]);
        return order with
        {
            Settings = Changed(settings, values).Normalize(),
            QuickSettings = ChangedQuick(order.QuickSettings, new AgentArguments(arguments["quick_settings"])).Normalize(),
            SoftProof = SoftProof(values, order.SoftProof),
        };
    }

    /// <summary>값을 모두 읽은 다음 앱의 설정을 바꿉니다. 중간에 틀린 값이 있으면 아무것도 바뀌지 않습니다.</summary>
    private void Keep(AgentArguments arguments, string? recipe)
    {
        AgentArguments values = new(arguments["settings"]);
        ShellPreferences current = preferences.Current;
        ExportSettings export = Changed(
            recipe is null ? current.Export : Recipe(recipe).ApplyTo(current.Export), values);
        QuickExportSettings quick = ChangedQuick(current.QuickExport, new AgentArguments(arguments["quick_settings"]));
        SoftProofPreferences proof = SoftProof(values, current.SoftProof);
        if (export != current.Export)
        {
            preferences.UpdateExport(_ => export);
        }
        if (quick != current.QuickExport)
        {
            preferences.UpdateQuickExport(_ => quick);
        }
        if (proof != current.SoftProof)
        {
            preferences.UpdateSoftProof(_ => proof);
        }
    }

    private static ExportSettings Changed(ExportSettings current, AgentArguments values)
    {
        if (values.Has("verification"))
        {
            throw new AgentToolException("negaflow for Windows has no verification setting; leave it out");
        }
        if (values.OptionalString("format") == "rawScanTIFF")
        {
            throw new AgentToolException("negaflow for Windows has no rawScanTIFF format; use original_raw");
        }
        return current with
        {
            Format = values.Choice("format", Formats) ?? current.Format,
            ColorSpace = values.Choice("color_space", ColorSpaces) ?? current.ColorSpace,
            Dpi = values.Int("dpi", 1, 9_600) ?? current.Dpi,
            LongEdge = values.Int("long_edge", 0, 60_000) ?? current.LongEdge,
            JpegQuality = values.Double("jpeg_quality", 0, 1) ?? current.JpegQuality,
            TiffCompression = Compression(values) ?? current.TiffCompression,
            TiffBitDepth = BitDepth(values, "tiff_bits") ?? current.TiffBitDepth,
            PngBitDepth = BitDepth(values, "png_bits") ?? current.PngBitDepth,
            PreserveAlpha = values.Bool("preserve_alpha") ?? current.PreserveAlpha,
            MetadataPolicy = values.Choice("metadata", MetadataPolicies) ?? current.MetadataPolicy,
            OutputSharpening = values.Double("sharpening", 0, 1) ?? current.OutputSharpening,
            OutputSharpeningMedium = values.Choice("sharpening_medium", Media) ?? current.OutputSharpeningMedium,
            WriteSidecar = values.Bool("sidecar") ?? current.WriteSidecar,
            WriteMainFlatMaster = values.Bool("flat_master") ?? current.WriteMainFlatMaster,
            WriteOriginalRaw = values.Bool("original_raw") ?? current.WriteOriginalRaw,
            NamingTemplate = NamePattern(values) ?? current.NamingTemplate,
            SequenceStart = values.Int("sequence_start", 1, 999_999) ?? current.SequenceStart,
            FolderPath = Folder(values) ?? current.FolderPath,
        };
    }

    private static QuickExportSettings ChangedQuick(QuickExportSettings current, AgentArguments values)
    {
        if (values.Has("png_bits"))
        {
            throw new AgentToolException("quick export on Windows always writes 16-bit PNG; leave out png_bits");
        }
        return current with
        {
            Format = values.Choice("format", QuickFormats) ?? current.Format,
            Dpi = values.Int("dpi", 1, 9_600) ?? current.Dpi,
            LongEdge = values.Int("long_edge", 0, 60_000) ?? current.LongEdge,
            JpegQuality = values.Double("jpeg_quality", 0, 1) ?? current.JpegQuality,
            FolderPath = Folder(values) ?? current.FolderPath,
        };
    }

    /// <summary>화면은 LZW 를 내주지 않습니다. 같은 무손실인 Deflate 로 바꿉니다.</summary>
    private static DevelopTiffCompression? Compression(AgentArguments values) =>
        values.OptionalString("tiff_compression") == "lzw"
            ? DevelopTiffCompression.Deflate
            : values.Choice("tiff_compression", Compressions);

    private static int? BitDepth(AgentArguments values, string key) => values.Int(key) switch
    {
        null => null,
        (8 or 16) and { } bits => bits,
        _ => throw new AgentToolException($"{key} must be 8 or 16"),
    };

    private static string? NamePattern(AgentArguments values) => values.OptionalString("name_pattern") switch
    {
        null => null,
        { } pattern when ExportNamingTemplate.IsValid(pattern) => pattern,
        _ => throw new AgentToolException(
            $"name_pattern can use {{{string.Join("}, {", ExportNamingTemplate.Tokens)}}}"),
    };

    private static string? Folder(AgentArguments values)
    {
        if (values.OptionalString("folder") is not { } path)
        {
            return null;
        }
        string folder = AgentPaths.Full(path);
        return Directory.Exists(folder)
            ? folder
            : throw new AgentToolException($"{folder} is not an existing folder");
    }

    private static SoftProofPreferences SoftProof(AgentArguments values, SoftProofPreferences current)
    {
        if (values.OptionalString("printer_profile") is { } printer)
        {
            current = current with { PrinterProfilePath = AgentProfiles.Usable(printer) };
        }
        if (!values.Has("soft_proof"))
        {
            return current;
        }
        AgentArguments proof = new(values["soft_proof"]);
        if (proof.OptionalString("profile") is { } profile)
        {
            string path = AgentProfiles.Usable(profile);
            current = current with { ProfilePath = path, ProfileName = Path.GetFileNameWithoutExtension(path) };
        }
        return current with
        {
            Simulation = proof.Choice("simulation", Simulations) ?? current.Simulation,
            GamutWarningEnabled = proof.Bool("gamut_warning") ?? current.GamutWarningEnabled,
            IsEnabled = proof.Bool("enabled") ?? current.IsEnabled,
        };
    }

    private JsonObject Settings()
    {
        ExportSettings export = preferences.Current.ResolvedExport;
        QuickExportSettings quick = preferences.Current.ResolvedQuickExport;
        SoftProofPreferences proof = preferences.Current.SoftProof;
        return AgentJson.Fields(
            ("settings", AgentJson.Fields(
                ("format", AgentDevelopNames.Name(Formats, export.Format)),
                ("color_space", AgentDevelopNames.Name(ColorSpaces, export.ColorSpace)),
                ("dpi", export.Dpi),
                ("long_edge", export.LongEdge),
                ("jpeg_quality", export.JpegQuality),
                ("tiff_compression", AgentDevelopNames.Name(Compressions, export.TiffCompression)),
                ("tiff_bits", export.TiffBitDepth),
                ("png_bits", export.PngBitDepth),
                ("preserve_alpha", export.PreserveAlpha),
                ("metadata", AgentDevelopNames.Name(MetadataPolicies, export.MetadataPolicy)),
                ("sharpening", export.OutputSharpening),
                ("sharpening_medium", AgentDevelopNames.Name(Media, export.OutputSharpeningMedium)),
                ("sidecar", export.WriteSidecar),
                ("flat_master", export.WriteMainFlatMaster),
                ("original_raw", export.WriteOriginalRaw),
                ("name_pattern", export.NamingTemplate),
                ("sequence_start", export.SequenceStart),
                ("folder", export.FolderPath),
                ("printer_profile", proof.PrinterProfilePath is { Length: > 0 } printer ? printer : null),
                ("soft_proof", AgentJson.Fields(
                    ("enabled", proof.IsEnabled),
                    ("simulation", AgentDevelopNames.Name(Simulations, proof.Simulation)),
                    ("gamut_warning", proof.GamutWarningEnabled),
                    ("profile", proof.ProfileName is { Length: > 0 } name ? name : null))))),
            ("quick_settings", AgentJson.Fields(
                ("format", AgentDevelopNames.Name(QuickFormats, quick.Format)),
                ("dpi", quick.Dpi),
                ("long_edge", quick.LongEdge),
                ("jpeg_quality", quick.JpegQuality),
                ("folder", quick.FolderPath))),
            ("recipes", AgentJson.Array(preferences.Current.ExportRecipes.Recipes.Select(recipe => recipe.Name))));
    }

    private static (string, T)[] Names<T>() where T : struct, Enum =>
        [.. Enum.GetValues<T>().Select(value => (AgentJson.Name(value), value))];
}

internal static class AgentProfiles
{
    /// <summary>쓸 수 있는 ICC 파일의 경로. 비었거나 <c>none</c> 이면 빈 문자열입니다.</summary>
    public static string Usable(string path)
    {
        if (path is "" or "none")
        {
            return string.Empty;
        }
        string file = AgentPaths.Full(path);
        return SoftProofProfileReader.CanUseAsProof(file)
            ? file
            : throw new AgentToolException($"{file} is not a usable RGB ICC profile");
    }
}

/// <summary>사진을 고르고 내보내기를 시작합니다. 내보내기는 화면의 선택을 대상으로 돕니다.</summary>
internal static class AgentExportStart
{
    public static JsonNode Run(
        IReadOnlyList<Catalog.LibraryFrameSnapshot> frames,
        IAgentWorkspace workspace,
        IAgentExporter exporter,
        AgentExportOrder order)
    {
        if (exporter.IsRunning)
        {
            throw new AgentToolException("an export is already running; wait with job");
        }
        if (frames.Any(frame => frame.IsPreviewScan))
        {
            throw new AgentToolException("preview scans cannot be used here");
        }
        if (frames.FirstOrDefault(frame => !frame.CanDevelop) is { } blocked)
        {
            throw new AgentToolException($"{AgentPhotoIndex.Reference(blocked.Id)} cannot be developed");
        }
        workspace.Select([.. frames.Select(frame => frame.Id)]);
        exporter.Start(order);
        JsonObject status = exporter.Status as JsonObject ?? [];
        status["folder"] = order.Folder;
        return status;
    }
}
