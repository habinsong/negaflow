using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Library;
using static Negaflow.Shell.UnitTests.TestAssert;
using static Negaflow.Shell.UnitTests.TestFrameFactory;

namespace Negaflow.Shell.UnitTests;

/// <summary>마지막 편집 뒤 정착을 언제 시작하는지, 이웃과 캐시 식별이 무엇을 따르는지입니다.</summary>
internal static class PreviewSettleTests
{
    internal static void Run()
    {
        VerifyTiming();
        VerifyNeighborOrder();
        VerifyRecipeIdentity();
        VerifyCoordinatorAsync().GetAwaiter().GetResult();
    }

    private static void VerifyTiming()
    {
        var timing = new DevelopSettleTiming();
        timing.NoteEdit(TimeSpan.FromSeconds(10), pointerIsPressed: false);
        Check(timing.ExpectsNoMoreEdits(false), "settle_single_edit_does_not_wait");
        timing.NoteEdit(TimeSpan.FromSeconds(10.04), pointerIsPressed: false);
        Check(!timing.ExpectsNoMoreEdits(false), "settle_repeating_edits_wait");
        timing.NoteEdit(TimeSpan.FromSeconds(10.08), pointerIsPressed: true);
        Check(!timing.ExpectsNoMoreEdits(true), "settle_waits_while_pressed");
        Check(timing.ExpectsNoMoreEdits(false), "settle_starts_on_release");
    }

    private static void VerifyNeighborOrder()
    {
        string[] strip = ["a", "b", "c", "d"];
        var order = new NeighborPreviewOrder();
        Check(order.Around(strip, "b").SequenceEqual(["c", "a"]), "neighbor_next_first_by_default");
        order.NoteSelection(strip, "c", "b");
        Check(order.Around(strip, "b").SequenceEqual(["a", "c"]), "neighbor_follows_backward_step");
        Check(order.Around(strip, "a").SequenceEqual(["b"]), "neighbor_turns_back_at_the_end");
        order.NoteSelection(strip, null, "a");
        order.NoteSelection(strip, "a", "a");
        Check(order.Around(strip, "c").SequenceEqual(["b", "d"]), "neighbor_direction_survives_reopening");
        order.NoteSelection(strip, "a", "d");
        Check(order.Around(strip, "c").SequenceEqual(["d", "b"]), "neighbor_follows_forward_jump");
        Check(order.Around(strip, "missing").Count == 0, "neighbor_none_outside_the_strip");
    }

    private static void VerifyRecipeIdentity()
    {
        string source = Path.Combine(Path.GetTempPath(), "recipe-identity.tif");
        LibraryFrameSnapshot plain = Frame(new ManualBaseRgb(0.35, 0.15, 0.08), sourcePath: source) with
        {
            SourceMetadata = new LibrarySourceMetadata(4096UL, 100U, 100U, 3, 16, 1, 1),
        };
        LibraryFrameSnapshot frame = plain with { DefectRecipe = Region(mask: 40, revision: 1UL) };
        LibraryFrameSnapshot toned = frame with { Tone = frame.Tone with { Exposure = 0.5 } };
        Check(!Recipe(frame).Matches(Recipe(toned)), "recipe_changes_with_tone");
        Check(Recipe(toned).Matches(Recipe(toned with { Rating = 5 })), "recipe_ignores_marks");
        Check(Recipe(toned with { Tone = frame.Tone }).Matches(Recipe(frame)), "recipe_returns_to_the_same_value");
        Check(!Recipe(frame).Matches(Recipe(frame with { DefectRecipe = Region(mask: 41, revision: 1UL) })),
            "recipe_changes_with_the_mask");
        Check(!Recipe(frame).Matches(Recipe(plain)), "recipe_changes_when_defects_are_added");
        byte[] hash = Recipe(frame).Sha256();
        Check(hash.SequenceEqual(Recipe(frame with { Rating = 1 }).Sha256()) &&
            !hash.SequenceEqual(Recipe(toned).Sha256()) &&
            !hash.SequenceEqual(Recipe(plain).Sha256()), "recipe_hash_follows_the_recipe");

        // 화면용 요청이 편집을 내려놓으면 같은 레시피 스냅샷이라도 다른 그림입니다.
        DevelopExportRequest dropped = DevelopRequestFactory.Create(plain, Destination).Request!;
        Check(!DevelopedPreviewCacheRecipeCodec.Compose(dropped, frame.DefectRecipe).Matches(Recipe(frame)),
            "recipe_changes_when_the_request_drops_defects");
    }

    private static string Destination => Path.Combine(Path.GetTempPath(), "recipe-identity.png");

    private static DevelopedPreviewRecipe Recipe(LibraryFrameSnapshot frame) =>
        DevelopedPreviewCacheRecipeCodec.Compose(
            DevelopRequestFactory.Create(frame, Destination).Request!, frame.DefectRecipe);

    private static DefectRecipeSnapshot Region(byte mask, ulong revision)
    {
        byte[] pixels = new byte[4 * 4 * 4];
        Array.Fill(pixels, mask);
        return DefectRecipeSnapshot.Create(
            Guid.Parse("7f0f6a52-5a9d-4c0c-9df0-0a4f6f5a1c11"),
            revision,
            new DefectSourceIdentity(4096UL, new string('c', 64)),
            [
                new DefectEditItem(
                    Guid.Parse("2c1d8a35-0a5e-43de-8f0b-5b1f3b7a9e21"),
                    DefectEditKind.Region,
                    true,
                    1.0,
                    new DefectEditLabel(DefectEditLabelKind.Guided, 1),
                    new DefectEditSummary(DefectEditSummaryKind.ClassBreakdown, new DefectClassBreakdown([], 0.0)),
                    new DefectSize(100.0, 100.0),
                    [])
                {
                    RegionMask = new DefectMask(false, pixels),
                    RegionRoi = new DefectRect(8, 8, 4, 4),
                    RegionWidth = 4,
                    RegionHeight = 4,
                },
            ]);
    }

    private static async Task VerifyCoordinatorAsync()
    {
        var frame = Frame(null, sourcePath: Path.Combine(Path.GetTempPath(), "settle.tif"));
        bool pressed = false;
        var exporter = new EdgeExporter();
        var preview = new PreviewCoordinator(exporter, new InlineDispatcher(), () => 1280, () => pressed);
        List<PreviewOutcome> delivered = [];
        await preview.RequestAsync(frame, delivered.Add);
        Check(exporter.SettledCount == 1, "settle_new_frame_renders_the_settled_image");
        // 첫 화면 크기에서 잰 값은 창 크기에 따라 달라지므로 남기지 않습니다.
        Check(delivered is [{ Provisional: true, Settled: false }, { Provisional: false, Settled: true }],
            "settle_marks_the_first_look_as_provisional");
        Check(exporter.MeasuredRangeShape.SequenceEqual([false, true]), "settle_measures_the_range_shape_once");
        delivered.Clear();
        await preview.RequestAsync(Toned(frame, 50), delivered.Add);
        Check(delivered.Count > 0 && delivered.All(static outcome => !outcome.Provisional),
            "settle_edits_are_not_provisional");
        int settledBefore = exporter.SettledCount;

        // 한 칸 조절은 기다리지 않습니다. 붐비는 기계에서 한 번 밀릴 수 있어 가장 빠른 것을 봅니다.
        double fastest = double.MaxValue;
        for (int attempt = 1; attempt <= 3; ++attempt)
        {
            await Task.Delay(DevelopPreviewProxy.SettleWindow * 2.2);
            await preview.RequestAsync(Toned(frame, attempt), static _ => { });
            fastest = Math.Min(fastest, exporter.LastGapMilliseconds);
        }
        Check(exporter.SettledCount == settledBefore + 3, "settle_single_edits_each_settle");
        Check(fastest < DevelopPreviewProxy.SettleWindow.TotalMilliseconds / 2, "settle_single_edit_starts_at_once");

        await Task.Delay(DevelopPreviewProxy.SettleWindow * 2.2);
        pressed = true;
        await preview.RequestAsync(Toned(frame, 9), static _ => { });
        Check(exporter.LastGapMilliseconds >= DevelopPreviewProxy.SettleWindow.TotalMilliseconds - 20,
            "settle_waits_the_window_while_the_button_stays_down");
        Check(exporter.SettledCount == settledBefore + 4, "settle_happens_even_while_the_button_stays_down");
    }

    private static LibraryFrameSnapshot Toned(LibraryFrameSnapshot frame, int step) =>
        frame with { Tone = frame.Tone with { Exposure = step / 100.0 } };

    /// <summary>인터랙티브가 끝난 때부터 정착이 시작한 때까지를 잽니다.</summary>
    private sealed class EdgeExporter : IDevelopExporter
    {
        private readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
        private double interactiveEnded;

        internal int SettledCount { get; private set; }

        internal double LastGapMilliseconds { get; private set; }

        internal List<bool> MeasuredRangeShape { get; } = [];

        public DevelopExportResult Preview(DevelopExportRequest request, uint maximumWidth, uint maximumHeight,
            byte[] pixels, DevelopRun? run = null, SoftProofSettings? softProof = null, bool clippingOverlay = false)
        {
            MeasuredRangeShape.Add(request.MeasureRangeShape);
            if (maximumWidth >= DevelopPreviewProxy.FullMaxDimension)
            {
                LastGapMilliseconds = clock.Elapsed.TotalMilliseconds - interactiveEnded;
                ++SettledCount;
            }
            else
            {
                interactiveEnded = clock.Elapsed.TotalMilliseconds;
            }
            return DevelopTestResults.OkResult();
        }

        public DevelopExportResult Run(DevelopExportRequest request, DevelopRun? run = null) =>
            throw new NotSupportedException();

        public GrainMendDetectionResult DetectGrainMend(DevelopExportRequest request, DefectRect rawRoi,
            GrainMendDetectionOptions options, DevelopRun? run = null) => throw new NotSupportedException();
    }

    private sealed class InlineDispatcher : IUiDispatcher
    {
        public bool HasThreadAccess => true;

        public bool TryEnqueue(Action callback)
        {
            callback();
            return true;
        }
    }
}
