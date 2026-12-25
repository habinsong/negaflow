using System.Text.Json;
using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Agent.Tools;

namespace Negaflow.Shell.Agent;

/// <summary>앱이 서버에 알려 주는 것과 대신 해 주는 일.</summary>
public interface IAgentApplication
{
    /// <summary>지금 화면 언어·밝기. 대화창이 같은 모습으로 뜹니다.</summary>
    JsonObject Describe();

    /// <summary>가져오기·보내기 화면이 라이브러리를 잡고 있으면 거짓입니다.</summary>
    bool AllowsChanges { get; }

    /// <summary>대화창 없이 외부 앱이 부른 경우의 확인창.</summary>
    Task<bool> ConfirmAsync(string? action, string detail);
}

/// <summary>
/// 플러그인의 요청을 받아 앱 동작으로 옮깁니다. 실제 일은 <c>Tools/</c> 의 도구가 하고, 여기서는
/// 연결·권한·되돌리기 묶음만 다룹니다. 모든 일은 화면 스레드에서 합니다.
/// </summary>
/// <remarks>
/// 요청 한 줄: <c>{"id":1,"op":"tool","name":"develop_set","args":{…},"conversation":"…"}</c>.
/// 답 한 줄: <c>{"id":1,"ok":true,"body":{…},"images":["&lt;base64 jpeg&gt;"]}</c> 또는
/// <c>{"id":1,"ok":false,"error":"…"}</c>.
/// </remarks>
public sealed class AgentControlServer : IDisposable
{
    public const int ProtocolVersion = 1;
    private const string ScanTool = "scan";
    private static readonly TimeSpan DecisionWait = TimeSpan.FromMinutes(10);

    private readonly IAgentApplication application;
    private readonly AgentToolRouter router;
    private readonly AgentTurnHistory turns;
    private readonly IUiDispatcher dispatcher;
    private readonly AgentControlPipe pipe;
    private readonly HashSet<AgentConnection> windows = [];
    private readonly Dictionary<string, TaskCompletionSource<bool>> approvals = new(StringComparer.Ordinal);
    private readonly Dictionary<string, TaskCompletionSource<AgentArguments>> decisions = new(StringComparer.Ordinal);
    private readonly CancellationTokenSource lifetime = new();

    public AgentControlServer(
        IAgentApplication application,
        LibraryHostService library,
        AgentToolRouter router,
        IUiDispatcher dispatcher,
        string pipeName)
    {
        this.application = application;
        this.router = router;
        this.dispatcher = dispatcher;
        turns = new AgentTurnHistory(library);
        pipe = new AgentControlPipe(pipeName, OnLine, OnClosed);
    }

    public void Start() => pipe.Start();

    /// <summary>언어나 밝기가 바뀌었습니다. 열린 대화창이 <c>hello</c> 로 다시 읽습니다.</summary>
    public void AnnounceApplication() => Announce(new JsonObject { ["event"] = "application" });

    private void Announce(JsonObject message)
    {
        foreach (AgentConnection window in windows)
        {
            window.Send(message);
        }
    }

    public void Dispose()
    {
        lifetime.Cancel();
        pipe.Dispose();
        windows.Clear();
        CancelQuestions();
        lifetime.Dispose();
    }

    private void OnLine(AgentConnection connection, string line) =>
        dispatcher.TryEnqueue(() => _ = HandleAsync(connection, line));

    private void OnClosed(AgentConnection connection) => dispatcher.TryEnqueue(() =>
    {
        if (windows.Remove(connection) && windows.Count == 0)
        {
            CancelQuestions();
        }
    });

    private async Task HandleAsync(AgentConnection connection, string line)
    {
        JsonObject? request;
        try
        {
            request = JsonNode.Parse(line) as JsonObject;
        }
        catch (JsonException)
        {
            request = null;
        }
        if (request is null)
        {
            connection.Send(new JsonObject { ["ok"] = false, ["error"] = "invalid JSON" });
            return;
        }
        JsonNode? id = request["id"]?.DeepClone();
        try
        {
            AgentReply reply = await RespondAsync(connection, request);
            JsonObject answer = new() { ["id"] = id, ["ok"] = true, ["body"] = reply.Body };
            if (reply.Images.Count > 0)
            {
                answer["images"] = AgentJson.Array(reply.Images.Select(Convert.ToBase64String));
            }
            connection.Send(answer);
        }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            // 도구 하나의 실패가 앱을 닫아서는 안 됩니다. 이유는 그대로 모델에게 갑니다.
            connection.Send(new JsonObject { ["id"] = id?.DeepClone(), ["ok"] = false, ["error"] = error.Message });
        }
    }

    private async Task<AgentReply> RespondAsync(AgentConnection connection, JsonObject request)
    {
        AgentArguments envelope = new(request);
        AgentArguments arguments = new(request["args"]);
        string? conversation = envelope.OptionalString("conversation");
        switch (envelope.OptionalString("op"))
        {
            case "hello":
                if (envelope.Bool("window") == true)
                {
                    _ = windows.Add(connection);
                }
                JsonObject hello = application.Describe();
                hello["protocol"] = ProtocolVersion;
                return new AgentReply(hello);
            case "turn.begin":
                turns.Begin(
                    envelope.String("conversation"),
                    arguments.String("turn"),
                    arguments.Choice("permission", AgentTurnHistory.PermissionNames) ?? AgentPermission.ConfirmRisky);
                return AgentReply.Done;
            case "turn.end":
                if (conversation is not null)
                {
                    turns.End(conversation);
                }
                return AgentReply.Done;
            case "turn.revertible":
                return new AgentReply(new JsonObject
                {
                    ["turns"] = AgentJson.Array(turns.Revertible(envelope.String("conversation"))),
                });
            case "turn.revert":
                return new AgentReply(new JsonObject
                {
                    ["photos"] = turns.Revert(envelope.String("conversation"), arguments.String("turn")),
                });
            case "approval.answer":
                Answer(arguments.String("approval"), arguments.Bool("allow") == true);
                return AgentReply.Done;
            case "decide.answer":
                if (decisions.Remove(arguments.String("decision"), out TaskCompletionSource<AgentArguments>? asked))
                {
                    _ = asked.TrySetResult(arguments);
                }
                return AgentReply.Done;
            case "tool":
                return await RunToolAsync(connection, envelope.String("name"), arguments, conversation);
            default:
                throw new AgentToolException("unknown op");
        }
    }

    private async Task<AgentReply> RunToolAsync(
        AgentConnection connection, string name, AgentArguments arguments, string? conversation)
    {
        IAgentTool tool = router.Find(name) ?? throw new AgentToolException($"unknown tool {name}");
        AgentToolEffect effect = tool.EffectOf(arguments);
        if (effect != AgentToolEffect.Read)
        {
            if (!application.AllowsChanges && name != ScanTool)
            {
                throw new AgentToolException("the library is busy; wait and try again");
            }
            await AuthorizeAsync(effect, tool, arguments, conversation);
            if (tool.CanRevert(arguments))
            {
                turns.Record(AffectedPhotos(tool, arguments), conversation);
            }
        }
        void Report(JsonObject step) => AnnounceProgress(step, conversation, connection);
        if (tool is AgentDevelopSetTool develop && arguments["asks"] is not null)
        {
            return conversation is null || windows.Count == 0
                ? throw new AgentToolException("asks works only in the negaflow window; look at the photos and give each")
                : await develop.RunAsync(
                    arguments, Report, question => AskModelAsync(question, conversation), lifetime.Token);
        }
        return tool is IAgentReportingTool waiting
            ? await waiting.RunAsync(arguments, Report, lifetime.Token)
            : await tool.RunAsync(arguments, lifetime.Token);
    }

    /// <summary>대화창의 모델에게 사진 몇 장의 값을 묻습니다.</summary>
    private async Task<AgentArguments> AskModelAsync(JsonObject question, string conversation)
    {
        string id = Guid.NewGuid().ToString("D");
        TaskCompletionSource<AgentArguments> answer = new(TaskCreationOptions.RunContinuationsAsynchronously);
        decisions.Add(id, answer);
        question["event"] = "decide";
        question["decision"] = id;
        question["conversation"] = conversation;
        Announce(question);
        try
        {
            return await answer.Task.WaitAsync(DecisionWait, lifetime.Token);
        }
        catch (TimeoutException)
        {
            _ = decisions.Remove(id);
            return new AgentArguments(new JsonObject { ["error"] = "no answer" });
        }
    }

    private void AnnounceProgress(JsonObject step, string? conversation, AgentConnection caller)
    {
        step["event"] = "progress";
        step["conversation"] = conversation;
        if (conversation is not null)
        {
            Announce(step);
        }
        if (!windows.Contains(caller))
        {
            caller.Send(step);
        }
    }

    private static IReadOnlyList<LibraryFrameSnapshot> AffectedPhotos(IAgentTool tool, AgentArguments arguments)
    {
        try
        {
            return tool.AffectedPhotos(arguments);
        }
        catch (AgentToolException)
        {
            // 인자가 틀렸으면 도구가 같은 이유로 거절합니다.
            return [];
        }
    }

    /// <summary>원본이나 보정을 잃는 일은 어떤 모델이 어떤 권한으로 부르든 사용자가 허락해야 합니다.</summary>
    private async Task AuthorizeAsync(
        AgentToolEffect effect,
        IAgentTool tool,
        AgentArguments arguments,
        string? conversation)
    {
        switch (turns.Permission(conversation))
        {
            case AgentPermission.ReadOnly:
                throw new AgentToolException(
                    "this conversation is read-only; the user has to change the permission mode");
            case AgentPermission.Automatic when effect != AgentToolEffect.Destructive:
            case AgentPermission.ConfirmRisky when effect == AgentToolEffect.Change:
                return;
        }
        string? action = arguments.OptionalString("action");
        string detail = tool.ApprovalDetail(arguments);
        bool allowed = windows.Count > 0 && conversation is not null
            ? await AskWindowAsync(tool.Name, action, detail, conversation)
            : await application.ConfirmAsync(action, detail);
        if (!allowed)
        {
            throw new AgentToolException("the user declined this action");
        }
    }

    private Task<bool> AskWindowAsync(string tool, string? action, string detail, string conversation)
    {
        string id = Guid.NewGuid().ToString("D");
        TaskCompletionSource<bool> answer = new(TaskCreationOptions.RunContinuationsAsynchronously);
        approvals.Add(id, answer);
        JsonObject message = AgentJson.Fields(
            ("event", "approval"),
            ("approval", id),
            ("tool", tool),
            ("action", action),
            ("detail", detail),
            ("conversation", conversation));
        Announce(message);
        return answer.Task;
    }

    private void Answer(string id, bool allowed)
    {
        if (approvals.Remove(id, out TaskCompletionSource<bool>? waiting))
        {
            _ = waiting.TrySetResult(allowed);
        }
    }

    private void CancelQuestions()
    {
        TaskCompletionSource<AgentArguments>[] asked = [.. decisions.Values];
        decisions.Clear();
        foreach (TaskCompletionSource<AgentArguments> answer in asked)
        {
            _ = answer.TrySetResult(new AgentArguments(new JsonObject { ["stopped"] = true }));
        }
        TaskCompletionSource<bool>[] waiting = [.. approvals.Values];
        approvals.Clear();
        foreach (TaskCompletionSource<bool> answer in waiting)
        {
            _ = answer.TrySetResult(false);
        }
    }
}
