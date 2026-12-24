using Negaflow.Catalog;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>오래 걸리는 일(스캔·내보내기·현상)의 진행과 기다리기.</summary>
internal sealed class AgentJobTool(
    IAgentWorkspace workspace,
    AgentRendering rendering,
    IAgentJob scan,
    IAgentJob export) : IAgentTool
{
    private const int MaximumWaitSeconds = 600;
    private static readonly TimeSpan Interval = TimeSpan.FromMilliseconds(200);

    private enum Kind { Any, Scan, Export, Develop }

    private static readonly (string, Kind)[] Kinds =
        [.. Enum.GetValues<Kind>().Select(kind => (AgentJson.Name(kind), kind))];

    public string Name => "job";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Read;

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        Kind kind = arguments.Choice("kind", Kinds) ?? Kind.Any;
        long deadline = Environment.TickCount64 + ((arguments.Int("wait_seconds", 0, MaximumWaitSeconds) ?? 0) * 1000L);
        while (IsRunning(kind) && Environment.TickCount64 < deadline)
        {
            await Task.Delay(Interval, cancellationToken);
        }
        string message = workspace.Message;
        return new AgentReply(AgentJson.Fields(
            ("running", IsRunning(kind)),
            ("scan", kind is Kind.Any or Kind.Scan ? scan.Status : null),
            ("export", kind is Kind.Any or Kind.Export ? export.Status : null),
            ("developing", kind is Kind.Any or Kind.Develop ? rendering.Pending : null),
            ("message", message.Length == 0 ? null : message)));
    }

    private bool IsRunning(Kind kind) => kind switch
    {
        Kind.Scan => scan.IsRunning,
        Kind.Export => export.IsRunning,
        Kind.Develop => rendering.Pending > 0,
        _ => scan.IsRunning || export.IsRunning || rendering.Pending > 0,
    };
}
