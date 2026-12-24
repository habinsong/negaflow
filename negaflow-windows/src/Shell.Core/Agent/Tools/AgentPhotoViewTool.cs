using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>
/// 사진을 눈으로 보거나 수치로 잽니다. 기본은 화면 아래 필름스트립이 쓰는 썸네일이라 원본을 다시 풀지 않습니다.
/// </summary>
internal sealed class AgentPhotoViewTool(
    AgentPhotoIndex photos,
    AgentRendering rendering,
    IAgentImages images) : IAgentTool
{
    private const int ThumbnailEdge = 512;
    private const int LargeEdge = 1024;
    private const int SheetColumns = 4;
    private const int MaximumSheetPhotos = 16;
    private const int MaximumMeasuredPhotos = 40;

    private enum Mode { Look, Measure }

    private enum Size { Thumbnail, Large }

    private static readonly (string, Mode)[] Modes = [("look", Mode.Look), ("measure", Mode.Measure)];
    private static readonly (string, Size)[] Sizes = [("thumbnail", Size.Thumbnail), ("large", Size.Large)];

    public string Name => "photo_view";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Read;

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        IReadOnlyList<LibraryFrameSnapshot> frames = photos.Resolve(arguments);
        if (arguments.Choice("mode", Modes) == Mode.Measure)
        {
            return await MeasureAsync(frames, cancellationToken);
        }
        if (arguments.Choice("size", Sizes) == Size.Large)
        {
            if (frames.Count != 1)
            {
                throw new AgentToolException("size large takes one photo");
            }
            if (!photos.IsAvailable(frames[0]))
            {
                throw new AgentToolException("the original file is missing; size thumbnail still works");
            }
            AgentPixels large = await images.RenderAsync(frames[0], LargeEdge, cancellationToken);
            return new AgentReply(Caption(frames), [await images.EncodeJpegAsync(large)]);
        }
        if (frames.Count > MaximumSheetPhotos)
        {
            throw new AgentToolException($"look at {MaximumSheetPhotos} photos or fewer at once");
        }
        List<(LibraryFrameSnapshot Photo, AgentPixels Pixels)> shown = await ThumbnailsAsync(frames, cancellationToken);
        if (shown.Count == 0)
        {
            throw new AgentToolException("these photos have no thumbnail yet; try again in a moment");
        }
        AgentPixels picture = shown.Count == 1
            ? AgentSheet.Fit(shown[0].Pixels, ThumbnailEdge)
            : AgentSheet.Compose([.. shown.Select(item => item.Pixels)], SheetColumns);
        return new AgentReply(Caption([.. shown.Select(item => item.Photo)]), [await images.EncodeJpegAsync(picture)]);
    }

    private static JsonObject Caption(IReadOnlyList<LibraryFrameSnapshot> frames) => AgentJson.Fields(
        ("order", AgentJson.Array(frames.Select(frame => AgentPhotoIndex.Reference(frame.Id)))),
        ("columns", Math.Min(frames.Count, SheetColumns)));

    private async Task<List<(LibraryFrameSnapshot Photo, AgentPixels Pixels)>> ThumbnailsAsync(
        IReadOnlyList<LibraryFrameSnapshot> frames,
        CancellationToken cancellationToken)
    {
        List<(LibraryFrameSnapshot, AgentPixels)> shown = [];
        foreach (LibraryFrameSnapshot frame in frames)
        {
            if (await rendering.ThumbnailAsync(frame, cancellationToken) is { } jpeg &&
                await images.DecodeAsync(jpeg) is { } pixels)
            {
                shown.Add((frame, pixels));
            }
        }
        return shown;
    }

    /// <summary>밝기·채널 분포를 글자로 줍니다. 이미지보다 훨씬 짧고 색을 정확히 비교할 수 있습니다.</summary>
    private async Task<AgentReply> MeasureAsync(
        IReadOnlyList<LibraryFrameSnapshot> frames,
        CancellationToken cancellationToken)
    {
        if (frames.Count > MaximumMeasuredPhotos)
        {
            throw new AgentToolException($"measure at most {MaximumMeasuredPhotos} photos at once");
        }
        List<(LibraryFrameSnapshot Photo, AgentPixels Pixels)> shown = await ThumbnailsAsync(frames, cancellationToken);
        return new AgentReply(AgentJson.Array(shown
            .Select(item => (item.Photo, Bins: DevelopHistogramSampler.SampleBgra8(
                item.Pixels.Bgra, item.Pixels.Width, item.Pixels.Height)))
            .Where(item => item.Bins is not null)
            .Select(item => (JsonNode?)Describe(item.Bins!, AgentPhotoIndex.Reference(item.Photo.Id)))));
    }

    internal static JsonObject Describe(DevelopHistogramBins bins, string id)
    {
        double[] fractions = [0.01, 0.05, 0.25, 0.5, 0.75, 0.95, 0.99];
        int[][] channels = [bins.Red, bins.Green, bins.Blue];
        JsonArray Share(params ReadOnlySpan<int> counts)
        {
            double[] shares = new double[counts.Length];
            for (int index = 0; index < counts.Length; ++index)
            {
                shares[index] = Math.Round((double)counts[index] / Math.Max(bins.TotalPixels, 1) * 1000) / 10;
            }
            return AgentJson.Numbers(shares);
        }
        return AgentJson.Fields(
            ("id", id),
            ("luma_percentiles_1_5_25_50_75_95_99", AgentJson.Numbers(
                [.. fractions.Select(fraction => (double)Percentile(bins.Luma, fraction))])),
            ("mean_rgb", AgentJson.Numbers([.. channels.Select(channel => (double)Mean(channel))])),
            ("median_rgb", AgentJson.Numbers([.. channels.Select(channel => (double)Percentile(channel, 0.5))])),
            ("black_clip_percent_rgb", Share(bins.ShadowRed, bins.ShadowGreen, bins.ShadowBlue)),
            ("white_clip_percent_rgb", Share(bins.HighlightRed, bins.HighlightGreen, bins.HighlightBlue)));
    }

    private static int Level(int index, int count) => (index * 256 / count) + (128 / count);

    private static int Percentile(int[] counts, double fraction)
    {
        long total = counts.Sum(count => (long)count), seen = 0;
        for (int index = 0; index < counts.Length && total > 0; ++index)
        {
            seen += counts[index];
            if (seen >= total * fraction)
            {
                return Level(index, counts.Length);
            }
        }
        return total > 0 ? 255 : 0;
    }

    private static int Mean(int[] counts)
    {
        long total = counts.Sum(count => (long)count);
        return total == 0
            ? 0
            : (int)(counts.Select((count, index) => (long)count * Level(index, counts.Length)).Sum() / total);
    }
}
