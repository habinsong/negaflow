using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>오래 걸리는 일(스캔·내보내기·현상)의 진행과 기다리기.</summary>
internal sealed class AgentJobTool(
    IAgentWorkspace workspace,
    AgentRendering rendering,
    IAgentJob scan,
    IAgentJob export) : IAgentReportingTool
{
    private const int MaximumWaitSeconds = 600;
    private static readonly TimeSpan Interval = TimeSpan.FromMilliseconds(200);

    private enum Kind { Any, Scan, Export, Develop }

    private static readonly (string, Kind)[] Kinds =
        [.. Enum.GetValues<Kind>().Select(kind => (AgentJson.Name(kind), kind))];

    public string Name => "job";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Read;

    public async Task<AgentReply> RunAsync(
        AgentArguments arguments, Action<JsonObject> report, CancellationToken cancellationToken)
    {
        Kind kind = arguments.Choice("kind", Kinds) ?? Kind.Any;
        long deadline = Environment.TickCount64 + ((arguments.Int("wait_seconds", 0, MaximumWaitSeconds) ?? 0) * 1000L);
        JsonObject? shown = null;
        int most = 0;
        while (IsRunning(kind) && Environment.TickCount64 < deadline)
        {
            if (Progress(kind, ref most) is { } now && !JsonNode.DeepEquals(now, shown))
            {
                shown = now;
                report((JsonObject)now.DeepClone());
            }
            await Task.Delay(Interval, cancellationToken);
        }
        if (shown is not null)
        {
            report([]);
        }
        return new AgentReply(AgentJson.Fields(
            ("running", IsRunning(kind)),
            ("scan", kind is Kind.Any or Kind.Scan ? scan.Status : null),
            ("export", kind is Kind.Any or Kind.Export ? export.Status : null),
            ("developing", kind is Kind.Any or Kind.Develop ? rendering.Pending : null),
            ("last_error", workspace.Error)));
    }

    /// <summary>현상은 남은 수만 알 수 있어, 기다리는 동안 가장 많았던 수를 전체로 셉니다.</summary>
    private JsonObject? Progress(Kind kind, ref int most)
    {
        if (kind is Kind.Any or Kind.Scan && scan.IsRunning)
        {
            JsonNode? status = scan.Status;
            return Step("scan", status?["frame"], status?["frames"], status?["fraction"]);
        }
        if (kind is Kind.Any or Kind.Export && export.IsRunning)
        {
            JsonNode? status = export.Status;
            JsonNode? total = status?["total"];
            return Step("export", status?["done"], total, total is null ? status?["progress"] : null);
        }
        int left = rendering.Pending;
        most = Math.Max(most, left);
        return left > 0 ? Step("develop_set", most - left, most, null) : null;
    }

    private static JsonObject Step(string tool, JsonNode? done, JsonNode? total, JsonNode? fraction) => AgentJson.Fields(
        ("tool", tool), ("done", done?.DeepClone()), ("total", total?.DeepClone()), ("fraction", fraction?.DeepClone()));

    private bool IsRunning(Kind kind) => kind switch
    {
        Kind.Scan => scan.IsRunning,
        Kind.Export => export.IsRunning,
        Kind.Develop => rendering.Pending > 0,
        _ => scan.IsRunning || export.IsRunning || rendering.Pending > 0,
    };
}
