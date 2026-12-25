using Negaflow.Shell.Agent;
using Negaflow.Shell.Print;

namespace Negaflow.Shell.Views;

/// <summary>에이전트 플러그인이 인화 화면을 다루는 자리입니다.</summary>
public sealed partial class PrintWorkspaceView
{
    internal PrintLayoutTemplateStore LayoutTemplates => Templates;

    internal IReadOnlyList<string> LastExportedFiles => printSheetExport?.LastFiles ?? [];

    /// <summary>인화 설정이나 템플릿이 화면 밖에서 바뀌었습니다.</summary>
    internal void RefreshPrintSettings()
    {
        RefreshLayoutTemplates();
        SynchronizePrint();
    }

    internal Task ExportSheetsAsync(AgentExportOrder order) => printSheetExport is not { } runner
        ? Task.CompletedTask
        : order.Quick
            ? runner.RunQuickExportAsync(order.QuickSettings, order.SoftProof)
            : runner.RunExportAsync(order.Settings, order.SoftProof);
}
