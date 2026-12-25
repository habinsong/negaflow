using System.Text.Json.Nodes;
using Microsoft.UI.Dispatching;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Views;

namespace Negaflow.Shell.Agent;

/// <summary>현상·인화 화면의 내보내기를 시작하고, 어디까지 갔는지 기억합니다.</summary>
internal sealed class AgentExporter : IAgentExporter
{
    private const int ReportedFailures = 20;
    private const int ReportedFiles = 40;

    private readonly WorkspaceShellView shell;
    private readonly WorkspacePresentationState state;
    private ExportProgress progress;
    private ExportFailureReport? failures;
    private bool starting;
    private bool hasRun;
    private bool isPrint;

    public AgentExporter(WorkspaceShellView shell, WorkspacePresentationState state)
    {
        this.shell = shell;
        this.state = state;
        shell.DevelopWorkspace.ExportProgressChanged += (_, value) => OnProgress(value, print: false);
        shell.PrintWorkspace.ExportProgressChanged += (_, value) => OnProgress(value, print: true);
        shell.DevelopWorkspace.ExportFailuresChanged += (_, report) => failures = report;
        shell.PrintWorkspace.ExportFailuresChanged += (_, report) => failures = report;
    }

    public bool IsRunning => starting || shell.IsExporting;

    public JsonNode? Status
    {
        get
        {
            if (!hasRun)
            {
                return null;
            }
            bool running = IsRunning;
            IReadOnlyList<ExportFailure> failed = failures?.Items ?? [];
            // 이름 없는 실패는 사진 한 장이 아니라 내보내기 전체를 막은 이유입니다.
            string? error = failed.FirstOrDefault(item => item.Name.Length == 0)?.Reason;
            IReadOnlyList<string> files = running ? [] : LastFiles;
            return AgentJson.Fields(
                ("running", running),
                ("error", error),
                ("progress", running ? Math.Round(progress.Fraction, 2) : null),
                ("done", running && !isPrint ? progress.Completed : null),
                ("total", running && !isPrint ? progress.Total : null),
                ("failed", failed.Any(item => item.Name.Length > 0)
                    ? AgentJson.Array(failed.Where(item => item.Name.Length > 0).Take(ReportedFailures).Select(
                        item => AgentJson.Fields(("photo", item.Name), ("error", item.Reason))))
                    : null),
                ("files", files.Count > 0 ? AgentJson.Array(files.Take(ReportedFiles)) : null),
                ("file_count", files.Count > ReportedFiles ? files.Count : null));
        }
    }

    private IReadOnlyList<string> LastFiles =>
        isPrint ? shell.PrintWorkspace.LastExportedFiles : shell.DevelopWorkspace.ExportRunner.LastFiles;

    public void Start(AgentExportOrder order)
    {
        Begin(order.PrintLayout);
        if (order.PrintLayout)
        {
            // 판의 글자는 화면에 놓인 컨트롤을 그려서 얻습니다. 인화 화면이 보여야 그릴 수 있습니다.
            state.SelectWorkspace(WorkspaceModule.Print);
        }
        if (!shell.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () => _ = RunAsync(order)))
        {
            starting = false;
        }
    }

    public bool Retry()
    {
        if (IsRunning || failures?.Retry is not { } retry)
        {
            return false;
        }
        Begin(isPrint);
        _ = TrackAsync(retry());
        return true;
    }

    private void Begin(bool printLayout)
    {
        starting = true;
        hasRun = true;
        isPrint = printLayout;
        failures = null;
        progress = ExportProgress.Idle;
    }

    private Task RunAsync(AgentExportOrder order) => TrackAsync(order.PrintLayout
        ? shell.PrintWorkspace.ExportSheetsAsync(order)
        : order.Quick
            ? shell.DevelopWorkspace.ExportRunner.RunQuickExportAsync(order.QuickSettings, order.SoftProof)
            : shell.DevelopWorkspace.ExportRunner.RunExportAsync(order.Settings, order.SoftProof));

    private async Task TrackAsync(Task export)
    {
        try
        {
            await export;
        }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            failures = new ExportFailureReport([new ExportFailure(string.Empty, error.Message)]);
        }
        finally
        {
            starting = false;
        }
    }

    private void OnProgress(ExportProgress value, bool print)
    {
        if (!value.IsRunning)
        {
            return;
        }
        hasRun = true;
        isPrint = print;
        progress = value;
    }
}
