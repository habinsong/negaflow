using Negaflow.Shell.Agent;
using Negaflow.Shell.Views.Library.Scanner;

namespace Negaflow.Shell.Views;

/// <summary>에이전트 플러그인이 세 화면을 다루는 자리입니다.</summary>
public sealed partial class WorkspaceShellView
{
    private AgentController? agent;

    internal ScanSessionHost ScannerSession => scanSessionHost;

    internal bool IsExporting =>
        DevelopWorkspace.ExportRunner.IsRunning ||
        PrintWorkspace.PrintExportPanel.runner.IsRunning ||
        PrintWorkspace.IsSheetExportRunning;

    /// <summary>창이 앞으로 왔습니다. 그 사이 플러그인을 설치하거나 지웠을 수 있습니다.</summary>
    internal void RefreshAgent() => agent?.Refresh();

    internal void StopAgent()
    {
        agent?.Dispose();
        agent = null;
    }

    private void StartAgent()
    {
        if (agent is not null || libraryHost is not { } host || workspaceState is not { } state ||
            engineStatus is not { IsAvailable: true } ||
            DispatcherQueueUiDispatcher.CaptureForCurrentThread() is not { } dispatcher)
        {
            return;
        }
        agent = new AgentController(this, state, host, thumbnails, dispatcher);
        LibraryWorkspace.ControlsPanel.AgentButton.Attach(agent);
        DevelopWorkspace.LeftPanel.SourceRail.AgentButton.Attach(agent);
        PrintWorkspace.AgentButton.Attach(agent);
        agent.Refresh();
    }

    /// <summary>고른 사진을 세 화면에 똑같이 맞춥니다.</summary>
    internal void SelectPhotos(IReadOnlyList<string> frameIds)
    {
        if (libraryHost is not { } host)
        {
            return;
        }
        host.SetSelection(frameIds, frameIds.Count > 0 ? frameIds[0] : null);
        DevelopWorkspace.ReloadFrames();
        SyncDevelopMenu();
        SyncExportMenu();
    }

    /// <summary>사진 목록이 바뀌었습니다. 메뉴로 가져오거나 지운 뒤와 같습니다.</summary>
    internal void ReloadPhotos() => OnWorkspaceLibraryFramesChanged(this, EventArgs.Empty);
}
