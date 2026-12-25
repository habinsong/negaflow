using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent;

/// <summary>
/// develop_set 이 받는 조정값과 범위. 화면 슬라이더와 같은 범위를 씁니다.
/// </summary>
internal static class AgentDevelopFields
{
    internal sealed record NumberField(
        string Name,
        double Minimum,
        double Maximum,
        double Neutral,
        Func<LibraryFrameSnapshot, double> Read,
        Func<LibraryFrameSnapshot, double, LibraryFrameSnapshot> Write);

    internal sealed record FlagField(
        string Name,
        bool Neutral,
        Func<LibraryFrameSnapshot, bool> Read,
        Func<LibraryFrameSnapshot, bool, LibraryFrameSnapshot> Write);

    public static IReadOnlyList<NumberField> Numbers { get; } =
    [
        Tone("exposure", 5, tone => tone.Exposure, (tone, value) => tone with { Exposure = value }),
        Tone("contrast", 1, tone => tone.Contrast, (tone, value) => tone with { Contrast = value }),
        Tone("density", 1, tone => tone.Density, (tone, value) => tone with { Density = value }),
        Tone("highlight", 1, tone => tone.Highlight, (tone, value) => tone with { Highlight = value }),
        Tone("shadow", 1, tone => tone.Shadow, (tone, value) => tone with { Shadow = value }),
        Tone("whites", 2, tone => tone.Whites, (tone, value) => tone with { Whites = value }),
        Tone("blacks", 2, tone => tone.Blacks, (tone, value) => tone with { Blacks = value }),
        Tone("curveHighlights", 1, tone => tone.CurveHighlights, (tone, value) => tone with { CurveHighlights = value }),
        Tone("curveLights", 1, tone => tone.CurveLights, (tone, value) => tone with { CurveLights = value }),
        Tone("curveDarks", 1, tone => tone.CurveDarks, (tone, value) => tone with { CurveDarks = value }),
        Tone("curveShadows", 1, tone => tone.CurveShadows, (tone, value) => tone with { CurveShadows = value }),
        Color("warmth", 4, color => color.Warmth, (color, value) => color with { Warmth = value }),
        Color("tint", 4, color => color.Tint, (color, value) => color with { Tint = value }),
        Color("colorDepth", 1, color => color.ColorDepth, (color, value) => color with { ColorDepth = value }),
        Color("vibrance", 1, color => color.Vibrance, (color, value) => color with { Vibrance = value }),
        Color("saturation", 1, color => color.Saturation, (color, value) => color with { Saturation = value }),
        Color("redPrimary", 1, color => color.RedPrimary, (color, value) => color with { RedPrimary = value }),
        Color("greenPrimary", 1, color => color.GreenPrimary, (color, value) => color with { GreenPrimary = value }),
        Color("bluePrimary", 1, color => color.BluePrimary, (color, value) => color with { BluePrimary = value }),
        Texture("clarity", -1, texture => texture.Clarity, (texture, value) => texture with { Clarity = value }),
        Texture("vignette", -1, texture => texture.Vignette, (texture, value) => texture with { Vignette = value }),
        Texture("grain", 0, texture => texture.Grain, (texture, value) => texture with { Grain = value }),
        Texture("sharpness", 0, texture => texture.Sharpness, (texture, value) => texture with { Sharpness = value }),
        Texture("halation", 0, texture => texture.Halation, (texture, value) => texture with { Halation = value }),
        Noise("noiseReduction", 0, noise => noise.Strength, (noise, value) => noise with { Strength = value }),
        Noise("noiseReductionLuma", .5, noise => noise.Luma, (noise, value) => noise with { Luma = value }),
        Noise("noiseReductionChroma", .5, noise => noise.Chroma, (noise, value) => noise with { Chroma = value }),
        Noise("noiseReductionDarkTone", .5, noise => noise.DarkTone, (noise, value) => noise with { DarkTone = value }),
        Noise("noiseReductionDetail", .5, noise => noise.Detail, (noise, value) => noise with { Detail = value }),
        Noise("noiseReductionGrainProtect", 0, noise => noise.GrainProtect, (noise, value) => noise with { GrainProtect = value }),
        new(
            "baseScale", .5, 1.5, 1,
            photo => photo.Base.Scale,
            (photo, value) => photo with { Base = photo.Base with { Scale = value } }),
        new(
            "filmEmulationIntensity", 0, 1, DevelopRouteSelection.NewRecipeDefaultFilmEmulationIntensity,
            photo => photo.Route.FilmEmulationIntensity,
            (photo, value) => photo with { Route = photo.Route with { FilmEmulationIntensity = value } }),
    ];

    public static IReadOnlyList<FlagField> Flags { get; } =
    [
        new("autoBalance", true, photo => photo.AutoBalance, (photo, value) => photo with { AutoBalance = value }),
        new("autoLevels", false, photo => photo.AutoLevels, (photo, value) => photo with { AutoLevels = value }),
        new(
            "autoNeutralBalance", false,
            photo => photo.AutoNeutralBalance,
            (photo, value) => photo with { AutoNeutralBalance = value }),
    ];

    /// <summary>모델에게 주는 범위. 범위가 같은 칸을 묶습니다.</summary>
    public static JsonObject Sliders()
    {
        JsonObject sliders = [];
        foreach (var group in Numbers.GroupBy(field => (field.Minimum, field.Maximum)))
        {
            sliders[FormattableString.Invariant($"{group.Key.Minimum} to {group.Key.Maximum}")] =
                AgentJson.Array(group.Select(field => field.Name).Order(StringComparer.Ordinal));
        }
        return sliders;
    }

    public static NumberField? Number(string name) =>
        Numbers.FirstOrDefault(field => string.Equals(field.Name, name, StringComparison.Ordinal));

    private static FlagField? Flag(string name) =>
        Flags.FirstOrDefault(field => string.Equals(field.Name, name, StringComparison.Ordinal));

    /// <summary>
    /// 겹치기 전에 이름과 범위를 봅니다. 모르는 이름을 조용히 버리면 모델은 적용됐다고 믿습니다.
    /// </summary>
    public static JsonObject Validated(JsonNode change)
    {
        if (change is not JsonObject fields)
        {
            throw new AgentToolException("set must be an object");
        }
        foreach ((string key, JsonNode? value) in fields)
        {
            if (Number(key) is { } number)
            {
                if (value is not null && (AgentJson.Number(value) is not { } amount ||
                    amount < number.Minimum || amount > number.Maximum))
                {
                    throw new AgentToolException(FormattableString.Invariant(
                        $"{key} must be a number between {number.Minimum} and {number.Maximum}"));
                }
            }
            else if (Flag(key) is not null)
            {
                _ = AgentJson.Bool(value) ?? throw new AgentToolException($"{key} must be true or false");
            }
            else if (!AgentDevelopGroups.Names.Contains(key))
            {
                IEnumerable<string> known = Numbers.Select(field => field.Name)
                    .Concat(Flags.Select(field => field.Name))
                    .Concat(AgentDevelopGroups.Names)
                    .Order(StringComparer.Ordinal);
                throw new AgentToolException($"unknown setting {key}; use {string.Join(", ", known)}");
            }
        }
        return fields;
    }

    /// <summary>지금 값 위에 겹칩니다. null 은 기본값으로 되돌립니다.</summary>
    public static LibraryFrameSnapshot Merge(JsonObject change, LibraryFrameSnapshot photo)
    {
        foreach ((string key, JsonNode? value) in change)
        {
            if (Number(key) is { } number)
            {
                photo = number.Write(photo, AgentJson.Number(value) ?? number.Neutral);
            }
            else if (Flag(key) is { } flag)
            {
                photo = flag.Write(photo, AgentJson.Bool(value) ?? flag.Neutral);
            }
            else
            {
                photo = AgentDevelopGroups.Merge(key, value, photo);
            }
        }
        return photo;
    }

    /// <summary>지금 값에 더하고 범위 안으로 맞춥니다.</summary>
    public static LibraryFrameSnapshot Offset(
        IReadOnlyDictionary<string, double> offsets,
        LibraryFrameSnapshot photo)
    {
        foreach ((string key, double offset) in offsets)
        {
            if (Number(key) is { } field)
            {
                photo = field.Write(photo, Math.Clamp(field.Read(photo) + offset, field.Minimum, field.Maximum));
            }
        }
        return photo;
    }

    /// <summary>기본값과 다른 칸만. 모델이 읽는 양이 몇 배로 줄어듭니다.</summary>
    public static JsonObject Changes(LibraryFrameSnapshot photo)
    {
        JsonObject changes = [];
        foreach (NumberField field in Numbers)
        {
            double value = field.Read(photo);
            bool isUnused = field.Name == "filmEmulationIntensity" && photo.Route.FilmEmulation == FilmEmulation.None;
            if (value != field.Neutral && !isUnused)
            {
                changes[field.Name] = value;
            }
        }
        foreach (FlagField field in Flags.Where(field => field.Read(photo) != field.Neutral))
        {
            changes[field.Name] = field.Read(photo);
        }
        AgentDevelopGroups.AddChanges(photo, changes);
        return AgentJson.Rounded(changes) as JsonObject ?? [];
    }

    private static NumberField Tone(
        string name, double limit, Func<ToneAdjustment, double> read, Func<ToneAdjustment, double, ToneAdjustment> write) =>
        new(name, -limit, limit, 0, photo => read(photo.Tone), (photo, value) => photo with { Tone = write(photo.Tone, value) });

    private static NumberField Color(
        string name, double limit, Func<ColorModelRecipe, double> read, Func<ColorModelRecipe, double, ColorModelRecipe> write) =>
        new(
            name, -limit, limit, 0,
            photo => read(photo.ColorModel),
            (photo, value) => photo with { ColorModel = write(photo.ColorModel, value) });

    private static NumberField Texture(
        string name, double minimum, Func<TextureRecipe, double> read, Func<TextureRecipe, double, TextureRecipe> write) =>
        new(name, minimum, 1, 0, photo => read(photo.Texture), (photo, value) => photo with { Texture = write(photo.Texture, value) });

    private static NumberField Noise(
        string name, double neutral, Func<NoiseReductionRecipe, double> read,
        Func<NoiseReductionRecipe, double, NoiseReductionRecipe> write) =>
        new(
            name, 0, 1, neutral,
            photo => read(photo.NoiseReduction),
            (photo, value) => photo with { NoiseReduction = write(photo.NoiseReduction, value) });
}
