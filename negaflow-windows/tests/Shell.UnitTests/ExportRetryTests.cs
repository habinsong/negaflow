using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Develop;
using static Negaflow.Shell.UnitTests.DevelopTestResults;
using static Negaflow.Shell.UnitTests.TestAssert;
using static Negaflow.Shell.UnitTests.TestFrameFactory;

namespace Negaflow.Shell.UnitTests;

/// <summary>묶음 가운데 나가지 못한 것만 이유와 함께 남기고 다시 내는 규칙입니다.</summary>
internal static class ExportRetryTests
{
    public static void Run()
    {
        string root = Path.Combine(
            Path.GetTempPath(),
            "negaflow-export-retry-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            VerifyFailedDestinationIsRetriedAlone(root);
        }
        finally
        {
            Directory.Delete(root, true);
        }
    }

    private static LibraryFrameSnapshot Photo(string name) => Frame(
        new ManualBaseRgb(0.2, 0.2, 0.2),
        displayName: name,
        sourcePath: $@"C:\scans\{name}.tif") with { Id = name };

    private static IReadOnlyList<ExportBatchPlan> PlanInto(string folder, params string[] names) =>
        ExportBatchCoordinator.Plan(
            [.. names.Select(Photo)],
            new ExportSettings { FolderPath = folder, NamingTemplate = "{name}" });

    private static void VerifyFailedDestinationIsRetriedAlone(string root)
    {
        // 폴더가 설 자리에 파일이 있어 뒤의 두 장만 막힙니다.
        string blocker = Path.Combine(root, "Blocked");
        File.WriteAllText(blocker, "blocked");
        FakeExporter exporter = new(request =>
        {
            File.WriteAllText(request.DestinationPath, "image");
            return OkResult();
        });
        using var library = new LibraryHostService(new ImmediateUiDispatcher(), exporter);
        var coordinator = new ExportBatchCoordinator(library);
        List<ExportBatchItem> finished = [];
        coordinator.ItemChanged += (_, item) =>
        {
            if (item.State != ExportBatchItemState.Running)
            {
                lock (finished) { finished.Add(item); }
            }
        };
        IReadOnlyList<ExportBatchPlan> open = PlanInto(Path.Combine(root, "New"), "A", "B");
        IReadOnlyList<ExportBatchPlan> blocked = PlanInto(blocker, "C", "D");

        ExportBatchSummary first = coordinator
            .RunAsync([.. open, .. blocked], plan => plan.Settings.ToEncodingOptions())
            .GetAwaiter().GetResult();
        ExportBatchPlan[] failed =
        [
            .. finished.Where(item => item.State == ExportBatchItemState.Failed)
                .Select(item => item.Plan),
        ];
        Check(first is { Succeeded: 2, Failed: 2 }, "export_continues_past_a_blocked_folder");
        Check(
            failed.Select(plan => plan.Label).Order().SequenceEqual(["C", "D"]),
            "export_reports_only_the_blocked_photos");
        Check(
            open.All(plan => File.Exists(plan.DestinationPath)) &&
            File.ReadAllText(blocker) == "blocked",
            "export_creates_a_missing_folder_and_leaves_the_blocker");

        // 막던 것을 치운 뒤 그 자리에 다른 C 가 생겨도 덮지 않습니다.
        File.Delete(blocker);
        Directory.CreateDirectory(blocker);
        File.WriteAllText(Path.Combine(blocker, "C.jpg"), "theirs");
        int callsBefore = exporter.CallCount;
        ExportBatchSummary second = coordinator
            .RunAsync(ExportBatchCoordinator.Replan(failed), plan => plan.Settings.ToEncodingOptions())
            .GetAwaiter().GetResult();
        Check(
            second is { Total: 2, Succeeded: 2 } && exporter.CallCount == callsBefore + 2,
            "export_retries_only_what_failed");
        Check(
            File.ReadAllText(Path.Combine(blocker, "C.jpg")) == "theirs" &&
            File.Exists(Path.Combine(blocker, "C-2.jpg")) &&
            File.Exists(Path.Combine(blocker, "D.jpg")),
            "export_retry_never_overwrites");
    }
}
