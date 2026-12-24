using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Develop.Perspective;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>회전·뒤집기·크롭·수평·원근 변환.</summary>
internal sealed class AgentTransformTool(
    LibraryHostService library,
    AgentPhotoIndex photos,
    AgentRendering rendering,
    IAgentImages images) : IAgentTool
{
    private static readonly (string, PerspectiveMode)[] Modes =
        [.. Enum.GetValues<PerspectiveMode>().Select(mode => (AgentJson.Name(mode), mode))];

    public string Name => "transform";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Change;

    public IReadOnlyList<LibraryFrameSnapshot> AffectedPhotos(AgentArguments arguments) => photos.Resolve(arguments);

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        IReadOnlyList<LibraryFrameSnapshot> frames = photos.Resolve(arguments);
        int? rotate = arguments.Int("rotate");
        if (rotate is not (null or -90 or 90 or 180 or 270))
        {
            throw new AgentToolException("rotate must be 90, -90, 180 or 270");
        }
        double? straighten = arguments.Double("straighten", -45, 45);
        AgentRect? crop = arguments.Rect("crop");
        CropAspectOption? aspect = Aspect(arguments);
        AgentArguments perspective = new(arguments["perspective"]);
        PerspectiveMode? mode = perspective.Choice("mode", Modes);
        IReadOnlyList<PerspectiveGuideRecipe>? guides = Guides(perspective);
        Func<PerspectiveRecipe, PerspectiveRecipe>? sliders = Sliders(perspective);

        AgentDevelopEdit.Apply(library, frames, photo =>
        {
            ImageTransformRecipe transform = arguments.Bool("reset") == true
                ? ImageTransformRecipe.Identity
                : photo.ImageTransform;
            for (int turn = 0; turn < (((rotate ?? 0) / 90 % 4) + 4) % 4; ++turn)
            {
                transform = ImageTransformGeometry.Rotate(transform, clockwise: true);
            }
            if (arguments.Bool("flip_horizontal") == true)
            {
                transform = ImageTransformGeometry.Flip(transform, displayHorizontal: true);
            }
            if (arguments.Bool("flip_vertical") == true)
            {
                transform = ImageTransformGeometry.Flip(transform, displayHorizontal: false);
            }
            if (straighten is { } angle)
            {
                transform = transform with { StraightenAngle = angle };
            }
            uint width = photo.SourceMetadata?.PixelWidth ?? 0, height = photo.SourceMetadata?.PixelHeight ?? 0;
            if (aspect is { } option)
            {
                transform = CropAspect.Apply(transform, option, width, height);
            }
            if (crop is { } area)
            {
                // 도구는 왼쪽 위가 원점이고 저장값은 왼쪽 아래가 원점입니다.
                transform = transform with
                {
                    Crop = ImageCropRect.Within(area.X, 1 - area.Y - area.Height, area.Width, area.Height),
                };
            }
            else if (arguments.Bool("clear_crop") == true)
            {
                transform = transform with { Crop = null, CropAspect = null };
            }
            if (mode is { } chosen && chosen != PerspectiveMode.Guided)
            {
                transform = transform with
                {
                    Perspective = transform.Perspective with
                    {
                        Mode = chosen, SolvedVertical = 0, SolvedHorizontal = 0, SolvedRotate = 0,
                    },
                };
            }
            if (guides is not null || mode == PerspectiveMode.Guided)
            {
                transform = transform with
                {
                    Perspective = PerspectiveWorkflow.WithGuidedSolution(
                        transform.Perspective with { Guides = guides ?? transform.Perspective.Guides },
                        transform, width, height),
                };
            }
            return sliders is null
                ? photo with { ImageTransform = transform }
                : photo with
                {
                    ImageTransform = transform with { Perspective = sliders(transform.Perspective).Clamped() },
                };
        });
        if (mode is PerspectiveMode automatic && automatic is not (PerspectiveMode.Off or PerspectiveMode.Guided))
        {
            await SolveAsync(automatic, frames, cancellationToken);
        }
        bool isQueued = await rendering.RenderAsync(frames, cancellationToken);
        LibraryFrameSnapshot[] current = rendering.Current(frames);
        return new AgentReply(AgentJson.Fields(
            ("photos", frames.Count),
            ("rendering", AgentJson.Flag(isQueued)),
            ("transform", current.Length == 1 ? Describe(current[0].ImageTransform) : null)));
    }

    /// <summary>화면과 같이 지금 그림에서 선을 찾아 자동 원근을 풉니다.</summary>
    private async Task SolveAsync(
        PerspectiveMode mode,
        IReadOnlyList<LibraryFrameSnapshot> frames,
        CancellationToken cancellationToken)
    {
        foreach (LibraryFrameSnapshot photo in rendering.Current(frames))
        {
            if (photo.SourceMetadata is not { } source)
            {
                continue;
            }
            AgentPixels pixels = await images.RenderAsync(photo, PerspectiveLineDetector.AnalysisLongEdge, cancellationToken);
            PerspectiveSolution? solution = await Task.Run(() => PerspectiveWorkflow.SolveFromDisplay(
                pixels.Bgra, pixels.Width, pixels.Height, photo.ImageTransform,
                source.PixelWidth, source.PixelHeight, mode), cancellationToken);
            if (solution is not { } solved)
            {
                continue;
            }
            AgentDevelopEdit.Apply(library, rendering.Current([photo]), current => current with
            {
                ImageTransform = current.ImageTransform with
                {
                    Perspective = current.ImageTransform.Perspective with
                    {
                        SolvedVertical = solved.Vertical,
                        SolvedHorizontal = solved.Horizontal,
                        SolvedRotate = solved.Rotate,
                    },
                },
            });
        }
    }

    private static CropAspectOption? Aspect(AgentArguments arguments)
    {
        if (arguments["aspect"] is not { } value)
        {
            return null;
        }
        if (AgentJson.Number(value) is > 0 and double number)
        {
            return new CropAspectOption(string.Empty, number);
        }
        string text = AgentJson.String(value) ?? string.Empty;
        if (text == "free")
        {
            return new CropAspectOption(string.Empty, null);
        }
        double[] parts = [.. text.Split(':').Select(part => double.TryParse(
            part, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture,
            out double side) ? side : 0)];
        return parts.Length == 2 && parts[0] > 0 && parts[1] > 0
            ? new CropAspectOption(string.Empty, parts[0] / parts[1])
            : throw new AgentToolException("aspect must be like \"3:2\", a number, or \"free\"");
    }

    private static PerspectiveGuideRecipe[]? Guides(AgentArguments perspective)
    {
        if (perspective["guides"] is not JsonArray values)
        {
            return null;
        }
        if (values.Count is 0 or > PerspectiveRecipe.MaximumGuides)
        {
            throw new AgentToolException($"guides takes 1 to {PerspectiveRecipe.MaximumGuides} lines");
        }
        return [.. values.Select(line =>
        {
            if (line is not JsonArray { Count: 2 } ends)
            {
                throw new AgentToolException("each guide is [[x1, y1], [x2, y2]]");
            }
            (double startX, double startY) = AgentArguments.Point(ends[0], "guide");
            (double endX, double endY) = AgentArguments.Point(ends[1], "guide");
            return new PerspectiveGuideRecipe(startX, startY, endX, endY);
        })];
    }

    private static Func<PerspectiveRecipe, PerspectiveRecipe>? Sliders(AgentArguments perspective)
    {
        const double slider = PerspectiveRecipe.SliderLimit;
        double? vertical = perspective.Double("vertical", -slider, slider);
        double? horizontal = perspective.Double("horizontal", -slider, slider);
        double? rotate = perspective.Double("rotate", -PerspectiveRecipe.RotateLimit, PerspectiveRecipe.RotateLimit);
        double? aspect = perspective.Double("aspect", -slider, slider);
        double? scale = perspective.Double("scale", PerspectiveRecipe.ScaleMinimum, PerspectiveRecipe.ScaleMaximum);
        double? offsetX = perspective.Double("offset_x", -slider, slider);
        double? offsetY = perspective.Double("offset_y", -slider, slider);
        bool? constrain = perspective.Bool("constrain_crop");
        return (vertical ?? horizontal ?? rotate ?? aspect ?? scale ?? offsetX ?? offsetY) is null && constrain is null
            ? null
            : recipe => recipe with
            {
                Vertical = vertical ?? recipe.Vertical,
                Horizontal = horizontal ?? recipe.Horizontal,
                Rotate = rotate ?? recipe.Rotate,
                Aspect = aspect ?? recipe.Aspect,
                Scale = scale ?? recipe.Scale,
                OffsetX = offsetX ?? recipe.OffsetX,
                OffsetY = offsetY ?? recipe.OffsetY,
                ConstrainCrop = constrain ?? recipe.ConstrainCrop,
            };
    }

    internal static JsonNode? Describe(ImageTransformRecipe transform)
    {
        PerspectiveRecipe correction = transform.Perspective;
        JsonObject fields = AgentJson.Fields(
            ("rotation", transform.Rotation == ImageRotation.Degrees0 ? null : Degrees(transform.Rotation)),
            ("flip_horizontal", AgentJson.Flag(transform.FlipHorizontal)),
            ("flip_vertical", AgentJson.Flag(transform.FlipVertical)),
            ("straighten", transform.StraightenAngle == 0 ? null : transform.StraightenAngle),
            ("crop", transform.Crop is { } crop
                ? AgentJson.Numbers(crop.X, 1 - crop.Y - crop.Height, crop.Width, crop.Height)
                : null),
            ("aspect", transform.CropAspect),
            ("perspective", correction.IsIdentity ? null : AgentJson.Fields(
                ("mode", AgentJson.Name(correction.Mode)),
                ("vertical", correction.Vertical),
                ("horizontal", correction.Horizontal),
                ("rotate", correction.Rotate),
                ("aspect", correction.Aspect),
                ("scale", correction.Scale),
                ("offset_x", correction.OffsetX),
                ("offset_y", correction.OffsetY),
                ("constrain_crop", correction.ConstrainCrop))));
        return fields.Count == 0 ? null : AgentJson.Rounded(fields);
    }

    private static int Degrees(ImageRotation rotation) => rotation switch
    {
        ImageRotation.Degrees90 => 90,
        ImageRotation.Degrees180 => 180,
        ImageRotation.Degrees270 => 270,
        _ => 0,
    };
}
