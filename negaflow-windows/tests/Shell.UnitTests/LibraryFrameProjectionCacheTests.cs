using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Library;
using static Negaflow.Shell.UnitTests.TestAssert;
using static Negaflow.Shell.UnitTests.TestFrameFactory;

namespace Negaflow.Shell.UnitTests;

/// <summary>편집 한 번에 바뀐 사진만 다시 읽는지, 그러면서도 읽은 내용은 예전과 같은지입니다.</summary>
internal static class LibraryFrameProjectionCacheTests
{
    internal static void Run()
    {
        VerifyRepairsAndReuse();
        VerifyDefectProjection();
        VerifyHostKeepsUntouchedFrames();
    }

    private static void VerifyRepairsAndReuse()
    {
        var cache = new LibraryFrameProjectionCache();
        List<string> repairs = [];
        JsonObject broken = FrameRecord("broken", "broken.tif", 0.25);
        broken["rating"] = 9;
        broken["presetID"] = 5;
        LibraryFrameProjectionCache.Entry first = cache.Read(broken, repairs);
        Check(first.Read.Frame is { Rating: 5, LookPresetId: null }, "projection_repairs_two_broken_fields");
        Check(repairs.Count == 2 && (int)broken["rating"]! == 5 && broken["presetID"] is null,
            "projection_keeps_repairs_in_the_payload");
        Check(ReferenceEquals(cache.Read(broken, repairs), first) && repairs.Count == 2,
            "projection_reads_a_row_once");
        Check(!ReferenceEquals(cache.Read((JsonObject)broken.DeepClone(), repairs), first),
            "projection_reads_a_replaced_row_again");
    }

    private static void VerifyDefectProjection()
    {
        var cache = new LibraryFrameProjectionCache();
        JsonObject declared = FrameRecord("defects", "defects.tif", 0.0);
        declared["hasDefectEdits"] = true;
        LibraryFrameProjectionCache.Entry entry = cache.Read(declared, []);
        LibraryFrameSnapshot frame = entry.Read.Frame!;
        LibraryFrameSnapshot waiting = entry.WithDefects(frame, null, 0UL);
        Check(waiting.DefectRestorePending, "projection_waits_for_declared_defects");
        Check(ReferenceEquals(entry.WithDefects(frame, null, 0UL), waiting), "projection_reuses_the_same_state");
        Check(entry.WithDefects(frame, null, 1UL) is { DefectRecipeRevision: 1UL } advanced &&
            !ReferenceEquals(advanced, waiting), "projection_follows_the_defect_revision");
    }

    private static void VerifyHostKeepsUntouchedFrames()
    {
        string isolatedBase = Path.Combine(
            AppContext.BaseDirectory, "projection-tests", $"{Environment.ProcessId}-{Guid.NewGuid():N}");
        StorageRootSet roots = StorageRootResolver.ResolveForTests(isolatedBase).Roots!;
        try
        {
            using (CatalogSession seed = CatalogSession.Open(roots).Session!)
            {
                seed.Write(new CatalogSnapshot(
                    null,
                    new Dictionary<CatalogEntityTable, IReadOnlyList<CatalogEntityRow>>
                    {
                        [CatalogEntityTable.Frames] =
                        [
                            .. Enumerable.Range(1, 3).Select(index =>
                                new CatalogEntityRow($"f{index}", FrameRecord($"f{index}", $"{index}.tif", 0.0))),
                        ],
                    }));
            }
            using LibraryHostService host =
                new(new FakeDispatcher(accepts: true), new FakeExporter(_ => DevelopTestResults.OkResult()));
            host.Open(roots);
            LibraryFrameSnapshot[] before = [.. host.Frames];
            LibraryFrameError edited = host.EditFrameRecord("f2",
                record => AppliedBaseWriter.Apply(record, new ManualBaseRgb(0.7, 0.5, 0.3)));
            LibraryFrameSnapshot[] after = [.. host.Frames];
            Check(edited == LibraryFrameError.None && after.Length == 3 && after[1].AppliedBase is not null,
                "projection_shows_the_edit");
            Check(ReferenceEquals(before[0], after[0]) && ReferenceEquals(before[2], after[2]) &&
                !ReferenceEquals(before[1], after[1]), "projection_keeps_the_frames_that_did_not_change");
        }
        finally
        {
            try { Directory.Delete(isolatedBase, recursive: true); } catch (IOException) { }
        }
    }
}
