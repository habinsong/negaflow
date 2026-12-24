using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent;

/// <summary>묶음으로 다루는 조정: 포인트 커브, 색상 믹서, 컬러 그레이딩, 캘리브레이션, 흑백 토닝.</summary>
internal static class AgentDevelopGroups
{
    public static IReadOnlySet<string> Names { get; } = new HashSet<string>(StringComparer.Ordinal)
    {
        "pointCurves", "colorMixer", "colorGrading", "calibration", "bwToning",
    };

    /// <summary>색상별 믹서 순서. 모델은 색 이름으로 쓰고 저장은 배열입니다.</summary>
    public static IReadOnlyList<string> MixerBands { get; } =
        ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"];

    private static readonly (string Name, Func<PrimaryCalibrationRecipe, double> Read,
        Func<PrimaryCalibrationRecipe, double, PrimaryCalibrationRecipe> Write)[] Calibration =
    [
        ("redHue", value => value.RedHue, (value, amount) => value with { RedHue = amount }),
        ("redSat", value => value.RedSaturation, (value, amount) => value with { RedSaturation = amount }),
        ("greenHue", value => value.GreenHue, (value, amount) => value with { GreenHue = amount }),
        ("greenSat", value => value.GreenSaturation, (value, amount) => value with { GreenSaturation = amount }),
        ("blueHue", value => value.BlueHue, (value, amount) => value with { BlueHue = amount }),
        ("blueSat", value => value.BlueSaturation, (value, amount) => value with { BlueSaturation = amount }),
    ];

    private static AgentToolException WrongShape =>
        new("a grouped setting has the wrong shape; call develop_options for its format");

    public static LibraryFrameSnapshot Merge(string name, JsonNode? value, LibraryFrameSnapshot photo) => name switch
    {
        "pointCurves" => photo with
        {
            PointCurves = value is null ? PointCurveRecipe.Identity : Curves(Object(value), photo.PointCurves),
        },
        "colorMixer" => photo with
        {
            ColorMixer = value is null ? ColorMixerRecipe.Identity : Mixer(Object(value), photo.ColorMixer),
        },
        "colorGrading" => photo with
        {
            ColorGrading = value is null ? ColorGradingRecipe.Identity : Grading(Object(value), photo.ColorGrading),
        },
        "calibration" => photo with
        {
            PrimaryCalibration = value is null
                ? PrimaryCalibrationRecipe.Identity
                : Calibrated(Object(value), photo.PrimaryCalibration),
        },
        "bwToning" => photo with
        {
            BwToning = value is null ? BwToningRecipe.None : Toning(Object(value), photo.BwToning),
        },
        _ => throw WrongShape,
    };

    public static void AddChanges(LibraryFrameSnapshot photo, JsonObject changes)
    {
        PointCurveRecipe curves = photo.PointCurves;
        Add(changes, "pointCurves", AgentJson.Fields(
            ("rgb", Curve(curves.Rgb)), ("red", Curve(curves.Red)),
            ("green", Curve(curves.Green)), ("blue", Curve(curves.Blue))));
        ColorMixerRecipe mixer = photo.ColorMixer;
        Add(changes, "colorMixer", AgentJson.Fields(
            ("hue", Bands(mixer.Hue)), ("saturation", Bands(mixer.Saturation)), ("luminance", Bands(mixer.Luminance))));
        ColorGradingRecipe grading = photo.ColorGrading, neutral = ColorGradingRecipe.Identity;
        Add(changes, "colorGrading", AgentJson.Fields(
            ("shadows", Region(grading.Shadows)),
            ("midtones", Region(grading.Midtones)),
            ("highlights", Region(grading.Highlights)),
            ("blending", grading.Blending == neutral.Blending ? null : grading.Blending),
            ("balance", grading.Balance == neutral.Balance ? null : grading.Balance)));
        JsonObject calibration = [];
        foreach ((string name, Func<PrimaryCalibrationRecipe, double> read, _) in Calibration)
        {
            if (read(photo.PrimaryCalibration) is not 0 and double amount)
            {
                calibration[name] = amount;
            }
        }
        Add(changes, "calibration", calibration);
        if (photo.BwToning.Mode != BwToningMode.None)
        {
            changes["bwToning"] = AgentJson.Fields(
                ("mode", AgentJson.Name(photo.BwToning.Mode)),
                ("shadowHue", photo.BwToning.ShadowHue),
                ("highlightHue", photo.BwToning.HighlightHue),
                ("strength", photo.BwToning.Strength));
        }
    }

    private static void Add(JsonObject changes, string name, JsonObject value)
    {
        if (value.Count > 0)
        {
            changes[name] = value;
        }
    }

    private static PointCurveRecipe Curves(JsonObject change, PointCurveRecipe curves)
    {
        foreach ((string channel, JsonNode? value) in change)
        {
            PointCurvePoint[] points = value is null ? [] : Points(value);
            curves = channel switch
            {
                "rgb" => curves with { Rgb = points },
                "red" => curves with { Red = points },
                "green" => curves with { Green = points },
                "blue" => curves with { Blue = points },
                _ => throw WrongShape,
            };
        }
        return curves;
    }

    private static PointCurvePoint[] Points(JsonNode value)
    {
        if (value is not JsonArray { Count: <= PointCurveRecipe.MaximumPointsPerChannel } items)
        {
            throw WrongShape;
        }
        PointCurvePoint[] points = [.. items.Select(item =>
        {
            JsonObject point = Object(item);
            return new PointCurvePoint(Amount(point["x"], 0, 1), Amount(point["y"], 0, 1));
        })];
        for (int index = 1; index < points.Length; ++index)
        {
            if (points[index].X <= points[index - 1].X)
            {
                throw new AgentToolException("pointCurves x values must increase");
            }
        }
        return points;
    }

    private static JsonArray? Curve(IReadOnlyList<PointCurvePoint> points) => points.Count == 0
        ? null
        : new JsonArray([.. points.Select(point => (JsonNode)new JsonObject { ["x"] = point.X, ["y"] = point.Y })]);

    private static ColorMixerRecipe Mixer(JsonObject change, ColorMixerRecipe mixer)
    {
        foreach ((string axis, JsonNode? value) in change)
        {
            mixer = axis switch
            {
                "hue" => mixer with { Hue = BandValues(value, mixer.Hue) },
                "saturation" => mixer with { Saturation = BandValues(value, mixer.Saturation) },
                "luminance" => mixer with { Luminance = BandValues(value, mixer.Luminance) },
                _ => throw new AgentToolException("colorMixer uses hue, saturation, luminance"),
            };
        }
        return mixer;
    }

    /// <summary>색 이름으로 준 값만 바꿉니다. 여덟 값 배열을 그대로 준 것도 받습니다.</summary>
    private static double[] BandValues(JsonNode? value, IReadOnlyList<double> current)
    {
        if (value is null)
        {
            return new double[MixerBands.Count];
        }
        if (value is JsonArray { Count: ColorMixerRecipe.BandCount } all)
        {
            return [.. all.Select(BandAmount)];
        }
        double[] values = [.. current];
        foreach ((string band, JsonNode? amount) in Object(value))
        {
            int index = MixerBands.ToList().IndexOf(band);
            if (index < 0)
            {
                throw new AgentToolException($"colorMixer bands are {string.Join(", ", MixerBands)}");
            }
            values[index] = BandAmount(amount);
        }
        return values;
    }

    private static double BandAmount(JsonNode? value) => value is null
        ? 0
        : AgentJson.Number(value) is { } amount && amount is >= -1 and <= 1
            ? amount
            : throw new AgentToolException("colorMixer values must be between -1 and 1");

    private static JsonObject? Bands(IReadOnlyList<double> values)
    {
        JsonObject bands = [];
        for (int index = 0; index < Math.Min(values.Count, MixerBands.Count); ++index)
        {
            if (values[index] != 0)
            {
                bands[MixerBands[index]] = values[index];
            }
        }
        return bands.Count == 0 ? null : bands;
    }

    private static ColorGradingRecipe Grading(JsonObject change, ColorGradingRecipe grading)
    {
        foreach ((string key, JsonNode? value) in change)
        {
            grading = key switch
            {
                "shadows" => grading with { Shadows = Region(value, grading.Shadows) },
                "midtones" => grading with { Midtones = Region(value, grading.Midtones) },
                "highlights" => grading with { Highlights = Region(value, grading.Highlights) },
                "blending" => grading with { Blending = value is null ? .5 : Amount(value, 0, 1) },
                "balance" => grading with { Balance = value is null ? 0 : Amount(value, -1, 1) },
                _ => throw WrongShape,
            };
        }
        return grading;
    }

    private static ColorGradeRegionRecipe Region(JsonNode? value, ColorGradeRegionRecipe region)
    {
        if (value is null)
        {
            return default;
        }
        foreach ((string key, JsonNode? amount) in Object(value))
        {
            region = key switch
            {
                "hue" => region with { Hue = Amount(amount, 0, 360) },
                "saturation" => region with { Saturation = Amount(amount, 0, 1) },
                "luminance" => region with { Luminance = Amount(amount, -1, 1) },
                _ => throw WrongShape,
            };
        }
        return region;
    }

    private static JsonObject? Region(ColorGradeRegionRecipe region) => region == default
        ? null
        : new JsonObject
        {
            ["hue"] = region.Hue, ["saturation"] = region.Saturation, ["luminance"] = region.Luminance,
        };

    private static PrimaryCalibrationRecipe Calibrated(JsonObject change, PrimaryCalibrationRecipe calibration)
    {
        foreach ((string key, JsonNode? value) in change)
        {
            int index = Array.FindIndex(Calibration, field => field.Name == key);
            calibration = index < 0
                ? throw WrongShape
                : Calibration[index].Write(calibration, value is null ? 0 : Amount(value, -1, 1));
        }
        return calibration;
    }

    /// <summary>
    /// 화면처럼 종류를 바꾸면 그 종류의 색상각과 쓸 만한 세기로 시작합니다.
    /// </summary>
    private static BwToningRecipe Toning(JsonObject change, BwToningRecipe toning)
    {
        if (change["mode"] is { } mode)
        {
            BwToningMode chosen = AgentJson.String(mode) switch
            {
                "none" => BwToningMode.None,
                "selenium" => BwToningMode.Selenium,
                "sepia" => BwToningMode.Sepia,
                _ => throw new AgentToolException("bwToning mode must be one of none, selenium, sepia"),
            };
            if (chosen != toning.Mode)
            {
                toning = chosen == BwToningMode.None
                    ? BwToningRecipe.None
                    : BwToningRecipe.For(chosen, Math.Max(toning.Strength, BwToningRecipe.EngagedStrength));
            }
        }
        foreach ((string key, JsonNode? value) in change)
        {
            toning = key switch
            {
                "mode" => toning,
                "shadowHue" => toning with { ShadowHue = Amount(value, 0, 360) },
                "highlightHue" => toning with { HighlightHue = Amount(value, 0, 360) },
                "strength" => toning with { Strength = Amount(value, 0, 1) },
                _ => throw WrongShape,
            };
        }
        return toning;
    }

    private static JsonObject Object(JsonNode? value) => value as JsonObject ?? throw WrongShape;

    private static double Amount(JsonNode? value, double minimum, double maximum) =>
        AgentJson.Number(value) is { } number && number >= minimum && number <= maximum ? number : throw WrongShape;
}
