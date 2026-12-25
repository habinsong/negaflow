using System.Text.Json.Nodes;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>지금 화면·선택 상태와 화면 이동, 앱 전체 되돌리기.</summary>
internal sealed class AgentAppTool(
    LibraryHostService library,
    AgentPhotoIndex photos,
    IAgentWorkspace workspace,
    IAgentJob scan,
    IAgentJob export) : IAgentTool
{
    private const int ShownSelection = 50;

    private enum Action { State, Select, Show, Undo, Redo }

    private static readonly (string, Action)[] Actions =
        [.. Enum.GetValues<Action>().Select(action => (AgentJson.Name(action), action))];

    private static readonly (string, WorkspaceModule)[] Tabs =
        [.. Enum.GetValues<WorkspaceModule>().Select(module => (AgentJson.Name(module), module))];

    public string Name => "app";

    public AgentToolEffect EffectOf(AgentArguments arguments) =>
        arguments.OptionalString("action") is "undo" or "redo" ? AgentToolEffect.Change : AgentToolEffect.Read;

    public Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        Action action = arguments.Choice("action", Actions) ?? Action.State;
        switch (action)
        {
            case Action.Select:
                Select(photos.Resolve(arguments));
                break;
            case Action.Show:
                if (arguments.Choice("tab", Tabs) is { } tab)
                {
                    workspace.Tab = tab;
                }
                if (arguments.Has("photo"))
                {
                    Select([photos.One(arguments)]);
                }
                break;
            case Action.Undo or Action.Redo:
                if (!workspace.Undo(redo: action == Action.Redo))
                {
                    throw new AgentToolException(action == Action.Redo ? "nothing to redo" : "nothing to undo");
                }
                break;
        }
        return Task.FromResult(new AgentReply(State()));
    }

    private void Select(IReadOnlyList<Catalog.LibraryFrameSnapshot> frames) =>
        workspace.Select([.. frames.Select(frame => frame.Id)]);

    private JsonObject State()
    {
        IReadOnlyList<Catalog.LibraryFrameSnapshot> selected = photos.Selected;
        string message = workspace.Message;
        int count = library.Frames.Count(frame => !frame.IsPreviewScan);
        int shown = photos.Shown.Count;
        return AgentJson.Fields(
            ("tab", AgentJson.Name(workspace.Tab)),
            ("library", workspace.IsLibraryReady ? null : "loading"),
            ("photo_count", count),
            ("shown_count", shown == count ? null : shown),
            ("selected_count", selected.Count),
            ("selected", AgentJson.Array(selected.Take(ShownSelection).Select(frame => AgentPhotoIndex.Reference(frame.Id)))),
            ("active", library.ActiveFrameId is { } active ? AgentPhotoIndex.Reference(active) : null),
            ("scanner", AgentJson.Flag(workspace.HasScanner)),
            ("scanning", AgentJson.Flag(scan.IsRunning)),
            ("exporting", AgentJson.Flag(export.IsRunning)),
            ("message", message.Length == 0 ? null : message));
    }
}
