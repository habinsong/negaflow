using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>
/// 사진을 그림과 수치로 봅니다. 기본은 화면 아래 필름스트립이 쓰는 썸네일이라 원본을 다시 풀지 않습니다.
/// </summary>
internal sealed class AgentPhotoViewTool(
    AgentPhotoIndex photos,
    AgentPhotoReport report,
    IAgentImages images) : IAgentTool
{
    private const int LargeEdge = 1024;

    private enum Size { Thumbnail, Large }

    private static readonly (string, Size)[] Sizes = [("thumbnail", Size.Thumbnail), ("large", Size.Large)];

    public string Name => "photo_view";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Read;

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        IReadOnlyList<LibraryFrameSnapshot> frames = photos.Resolve(arguments);
        JsonObject fields = new() { ["sliders"] = AgentDevelopFields.Sliders() };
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
            fields["photos"] = await report.DescribeAsync(frames, [large]);
            return new AgentReply(fields, [await images.EncodeJpegAsync(large)]);
        }
        if (frames.Count > AgentPhotoReport.MaximumPhotos)
        {
            throw new AgentToolException($"look at {AgentPhotoReport.MaximumPhotos} photos or fewer at once");
        }
        AgentReply reply = await report.ReplyAsync(frames, fields, cancellationToken);
        return reply.Images.Count > 0
            ? reply
            : throw new AgentToolException("these photos have no thumbnail yet; try again in a moment");
    }
}
