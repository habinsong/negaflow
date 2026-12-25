using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent;

/// <summary>사진들과, 그 사진들에 대해 사용자가 한 말.</summary>
internal sealed record AgentAsk(string Text, LibraryFrameSnapshot[] Photos);

/// <summary>사진을 나눠 대화창의 모델에게 묻습니다. 사진 수가 늘어도 한꺼번에 물어 시간이 거의 늘지 않습니다.</summary>
internal sealed class AgentDecisions(AgentPhotoReport reporter, Func<JsonObject, Task<AgentArguments>> decide)
{
    private const int Groups = 8;
    private const int PhotosPerGroup = 8;

    private static IEnumerable<AgentAsk> Split(IReadOnlyList<AgentAsk> asks, int total) =>
        asks.SelectMany(ask => ask.Photos
            .Chunk(Math.Clamp((total + Groups - 1) / Groups, 1, PhotosPerGroup))
            .Select(photos => new AgentAsk(ask.Text, photos)));

    /// <summary>사진마다 받은 값과, 값을 받지 못한 사진의 이유.</summary>
    public async Task<(List<AgentArguments> Each, Dictionary<string, string> Problems)> ValuesAsync(
        IReadOnlyList<AgentAsk> asks,
        Action<JsonObject> report,
        CancellationToken cancellationToken)
    {
        List<AgentArguments> each = [];
        Dictionary<string, string> problems = new(StringComparer.Ordinal);
        int done = 0;
        int total = asks.Sum(ask => ask.Photos.Length);
        void ReportProgress() =>
            report(new JsonObject { ["tool"] = "develop_set", ["done"] = done, ["total"] = total });
        ReportProgress();
        try
        {
            List<(LibraryFrameSnapshot[] Group, Task<AgentArguments> Answer)> asked = [];
            foreach (AgentAsk ask in Split(asks, total))
            {
                AgentReply sheet = await reporter.ReplyAsync(
                    ask.Photos, new JsonObject { ["sliders"] = AgentDevelopFields.Sliders() }, cancellationToken);
                asked.Add((ask.Photos, decide(new JsonObject
                {
                    ["ask"] = ask.Text,
                    ["body"] = sheet.Body,
                    ["images"] = AgentJson.Array(sheet.Images.Select(Convert.ToBase64String)),
                })));
            }
            foreach ((LibraryFrameSnapshot[] group, Task<AgentArguments> waiting) in asked)
            {
                AgentArguments answer = await waiting;
                // 멈춘 답변이 사진 일부만 바꾸지 않게 합니다.
                if (answer.Bool("stopped") == true)
                {
                    throw new AgentToolException("the reply was stopped; nothing was changed");
                }
                each.AddRange((answer["each"] as JsonArray ?? []).Select(entry => new AgentArguments(entry)));
                if (answer.OptionalString("error") is { } reason)
                {
                    foreach (LibraryFrameSnapshot photo in group)
                    {
                        problems[photo.Id] = reason;
                    }
                }
                done += group.Length;
                ReportProgress();
            }
        }
        finally
        {
            report([]);
        }
        return (each, problems);
    }
}
