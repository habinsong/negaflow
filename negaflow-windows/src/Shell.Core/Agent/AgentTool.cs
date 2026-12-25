using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent;

/// <summary>도구 호출이 앱에 남기는 결과의 무게. 권한 확인이 이 값으로 갈립니다.</summary>
public enum AgentToolEffect
{
    Read,
    Change,

    /// <summary>되돌리기로 원래대로 만들 수 없지만 사진은 그대로인 일.</summary>
    Risky,

    /// <summary>원본 파일을 움직이거나 사진의 보정을 잃는 일.</summary>
    Destructive,
}

public interface IAgentTool
{
    string Name { get; }

    AgentToolEffect EffectOf(AgentArguments arguments);

    /// <summary>이 호출이 바꿀 사진. 차례 되돌리기가 직전 값을 적어 둡니다.</summary>
    IReadOnlyList<LibraryFrameSnapshot> AffectedPhotos(AgentArguments arguments) => [];

    /// <summary>되돌리기로 전 값을 살릴 수 있는 일인지. 아니면 그 차례에 되돌리기를 보이지 않습니다.</summary>
    bool CanRevert(AgentArguments arguments) => true;

    /// <summary>확인창에 동작 이름과 함께 보일 대상. 동작 이름은 화면이 언어에 맞춰 씁니다.</summary>
    string ApprovalDetail(AgentArguments arguments)
    {
        IEnumerable<string?> named = new[] { "name", "path", "recipe", "template" }.Select(arguments.OptionalString);
        return string.Join('\n', named.Append(AgentToolText.List(this, arguments)).OfType<string>());
    }

    Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken);
}

/// <summary>오래 기다리는 동안 진행을 알리는 도구.</summary>
internal interface IAgentReportingTool : IAgentTool
{
    /// <summary><paramref name="report"/> 는 기다리는 동안 바뀐 진행을 받습니다. 끝나면 빈 값이 옵니다.</summary>
    Task<AgentReply> RunAsync(AgentArguments arguments, Action<JsonObject> report, CancellationToken cancellationToken);

    Task<AgentReply> IAgentTool.RunAsync(AgentArguments arguments, CancellationToken cancellationToken) =>
        RunAsync(arguments, static _ => { }, cancellationToken);
}

public static class AgentToolText
{
    private const int ShownNames = 8;

    /// <summary>확인창에 쓸 사진 이름 목록.</summary>
    public static string? List(IAgentTool tool, AgentArguments arguments)
    {
        IReadOnlyList<LibraryFrameSnapshot> photos;
        try
        {
            photos = tool.AffectedPhotos(arguments);
        }
        catch (AgentToolException)
        {
            return null;
        }
        return List([.. photos.Select(LibraryFrameNaming.DisplayName)]);
    }

    public static string? List(IReadOnlyList<string> names)
    {
        ArgumentNullException.ThrowIfNull(names);
        if (names.Count == 0)
        {
            return null;
        }
        string shown = string.Join(", ", names.Take(ShownNames));
        return names.Count > ShownNames ? $"{shown} … ({names.Count})" : shown;
    }
}

public sealed class AgentToolRouter
{
    private readonly Dictionary<string, IAgentTool> tools;

    public AgentToolRouter(IEnumerable<IAgentTool> tools)
    {
        ArgumentNullException.ThrowIfNull(tools);
        this.tools = tools.ToDictionary(tool => tool.Name, StringComparer.Ordinal);
    }

    public IReadOnlyCollection<string> Names => tools.Keys;

    public IAgentTool? Find(string name) => tools.GetValueOrDefault(name);
}
