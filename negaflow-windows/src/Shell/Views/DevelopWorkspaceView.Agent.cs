using Negaflow.Shell.Views.Develop.Export;

namespace Negaflow.Shell.Views;

/// <summary>에이전트 플러그인이 현상 화면을 다루는 자리입니다.</summary>
public sealed partial class DevelopWorkspaceView
{
    internal DevelopExportRunner ExportRunner => LeftPanel.ExportPanel.runner;
}
