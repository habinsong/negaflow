using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent;

/// <summary>사진을 번호 붙은 판과 사진마다의 수치로 답합니다. 보는 도구와 사진을 바꾸는 도구가 같이 씁니다.</summary>
internal sealed class AgentPhotoReport(AgentRendering rendering, IAgentImages images)
{
    public const int MaximumPhotos = 64;
    private const int PhotosPerSheet = 16;
    public static readonly TimeSpan RenderingWait = TimeSpan.FromSeconds(60);

    /// <summary>다 그려질 때까지 기다렸다가 답합니다. 사진이 너무 많으면 기다리지 않고 장수만 줍니다.</summary>
    public async Task<AgentReply> ReplyAsync(
        IReadOnlyList<LibraryFrameSnapshot> frames,
        JsonObject fields,
        CancellationToken cancellationToken,
        Action<JsonObject>? report = null)
    {
        if (frames.Count > MaximumPhotos)
        {
            fields["count"] = frames.Count;
            fields["rendering"] = true;
            return new AgentReply(fields);
        }
        await rendering.WaitUntilRenderedAsync(frames, RenderingWait, report, cancellationToken);
        frames = rendering.Current(frames);
        AgentPixels?[] thumbnails = await Task.WhenAll(frames.Select(frame => ThumbnailAsync(frame, cancellationToken)));
        AgentPixels[] shown = [.. thumbnails.OfType<AgentPixels>()];
        byte[][] sheets = await Task.WhenAll(shown.Chunk(PhotosPerSheet).Select((sheet, index) => Task.Run(
            () => images.EncodeJpegAsync(AgentSheet.Compose(sheet, (index * PhotosPerSheet) + 1)), cancellationToken)));
        fields["photos"] = await DescribeAsync(frames, thumbnails);
        return new AgentReply(fields, sheets);
    }

    /// <summary>사진마다 판의 번호, 수치, 기본값과 다른 현상 값.</summary>
    public async Task<JsonArray> DescribeAsync(
        IReadOnlyList<LibraryFrameSnapshot> frames, IReadOnlyList<AgentPixels?> pictures)
    {
        JsonObject?[] measured = await Task.Run(
            () => pictures.Select(pixels => pixels is null ? null : Measure(pixels)).ToArray());
        JsonArray result = [];
        int number = 0;
        foreach ((LibraryFrameSnapshot frame, JsonObject? numbers) in frames.Zip(measured))
        {
            JsonObject settings = AgentDevelopFields.Changes(frame);
            JsonObject photo = numbers ?? [];
            photo["id"] = AgentPhotoIndex.Reference(frame.Id);
            photo["name"] = LibraryFrameNaming.DisplayName(frame);
            if (numbers is not null)
            {
                photo["n"] = ++number;
            }
            if (settings.Count > 0)
            {
                photo["settings"] = settings;
            }
            if (rendering.IsRendering(frame))
            {
                photo["rendering"] = true;
            }
            result.Add(photo);
        }
        return result;
    }

    private async Task<AgentPixels?> ThumbnailAsync(LibraryFrameSnapshot frame, CancellationToken cancellationToken) =>
        await rendering.ThumbnailAsync(frame, cancellationToken) is { } jpeg ? await images.DecodeAsync(jpeg) : null;

    private static JsonObject Measure(AgentPixels pixels)
    {
        if (DevelopHistogramSampler.SampleBgra8(pixels.Bgra, pixels.Width, pixels.Height) is not { } bins)
        {
            return [];
        }

        double Share(params ReadOnlySpan<int> counts) =>
            Math.Round((double)counts.ToArray().Max() / Math.Max(bins.TotalPixels, 1) * 1000) / 10;
        return new JsonObject
        {
            ["luma_5_50_95"] = AgentJson.Numbers(
                Percentile(bins.Luma, 0.05), Percentile(bins.Luma, 0.5), Percentile(bins.Luma, 0.95)),
            ["median_rgb"] = AgentJson.Numbers(
                Percentile(bins.Red, 0.5), Percentile(bins.Green, 0.5), Percentile(bins.Blue, 0.5)),
            ["clipped_percent"] = AgentJson.Numbers(
                Share(bins.ShadowRed, bins.ShadowGreen, bins.ShadowBlue),
                Share(bins.HighlightRed, bins.HighlightGreen, bins.HighlightBlue)),
        };
    }

    private static int Percentile(int[] counts, double fraction)
    {
        long total = counts.Sum(count => (long)count), seen = 0;
        for (int index = 0; index < counts.Length && total > 0; ++index)
        {
            seen += counts[index];
            if (seen >= total * fraction)
            {
                return (index * 256 / counts.Length) + (128 / counts.Length);
            }
        }
        return total > 0 ? 255 : 0;
    }
}
