using Negaflow.Catalog;
using Negaflow.Interop;

namespace Negaflow.Shell.UnitTests.Defects;

/// <summary>
/// 결함 기록을 요청으로 옮긴 뒤 푼 마스크가 메모리에 남지 않는지 봅니다.
///
/// 투영은 기록에 매달려 라이브러리가 닫힐 때까지 삽니다. 예전에는 푼 마스크를 투영에 담아,
/// 적외선 기록 91장에서 2.9 GB 가 상주했습니다. 자동 메모리 한도(32 GB 기계에서 8.9 GB)를 넘긴
/// 원인이었습니다.
/// </summary>
internal static class DefectProjectionMemoryTests
{
    private const int Edge = 1_600;
    private const int Pixels = Edge * Edge;
    private const int Recipes = 12;

    internal static void Run()
    {
        AssertPlanesMatchStoredMasks();
        AssertProjectionsKeepMasksCompressed();
        AssertRetiredBuffersAreCollectedInBatches();
    }

    /// <summary>
    /// 버린 배열이 한도만큼 쌓일 때마다 수집을 한 번만 부탁하고, 그사이 수집이 돌았으면 앞서 센
    /// 것은 다시 세지 않습니다.
    /// </summary>
    private static void AssertRetiredBuffersAreCollectedInBatches()
    {
        int completed = 0, requests = 0;
        RetiredBufferTally tally = new(100L, () => completed, () => ++requests);
        tally.Add(60L);
        tally.Add(0L);
        int beforeThreshold = requests;
        tally.Add(60L);
        int atThreshold = requests;
        tally.Add(60L);
        completed = 1;
        tally.Add(60L);
        int afterAutomaticCollection = requests;
        tally.Add(60L);
        if ((beforeThreshold, atThreshold, afterAutomaticCollection, requests) != (0, 1, 1, 2))
        {
            throw new InvalidOperationException(
                $"retired buffers: {beforeThreshold} {atThreshold} {afterAutomaticCollection} {requests}");
        }
    }

    /// <summary>한 번에 읽는 조각보다 큰 마스크가 화소 그대로 풀리는지 봅니다.</summary>
    private static void AssertPlanesMatchStoredMasks()
    {
        byte[] rgba = Pattern(Pixels * 4, seed: 3);
        byte[] attenuation = Pattern(Pixels * 2, seed: 7);
        DefectRecipeSnapshot recipe = Recipe(
            Infrared(rgba, attenuation),
            Region(rgba));
        (IReadOnlyList<DevelopDefectRegionEdit> regions, IReadOnlyList<DevelopDefectInfraredEdit> infrared) =
            Project(recipe);
        DevelopDefectInfraredCluster cluster = infrared.Single().Clusters.Single();
        byte[] core = cluster.CoreMask.ToArray();
        for (int pixel = 0; pixel < Pixels; ++pixel)
        {
            if (core[pixel] != rgba[pixel * 4])
            {
                throw new InvalidOperationException($"적외선 핵심 마스크가 {pixel} 번째 화소부터 다릅니다");
            }
        }
        if (!cluster.AttenuationR16!.Value.ToArray().AsSpan().SequenceEqual(attenuation))
        {
            throw new InvalidOperationException("적외선 감쇠 창이 저장한 값과 다릅니다");
        }
        if (!regions.Single().Mask.ToArray().AsSpan().SequenceEqual(rgba))
        {
            throw new InvalidOperationException("영역 마스크가 저장한 값과 다릅니다");
        }
    }

    private static void AssertProjectionsKeepMasksCompressed()
    {
        byte[] rgba = new byte[Pixels * 4];
        byte[] attenuation = new byte[Pixels * 2];
        rgba[0] = 255;
        attenuation[1] = 0x80;
        DefectRecipeSnapshot[] recipes = Enumerable.Range(0, Recipes)
            .Select(_ => Recipe(Infrared(rgba, attenuation)))
            .ToArray();
        long before = GC.GetTotalMemory(forceFullCollection: true);
        foreach (DefectRecipeSnapshot recipe in recipes)
        {
            _ = Project(recipe);
        }
        long kept = GC.GetTotalMemory(forceFullCollection: true) - before;
        GC.KeepAlive(recipes);
        // 푼 마스크 한 장(핵심 + 감쇠)이 화소당 3바이트입니다. 열두 장이 다 남으면 88 MB 입니다.
        if (kept > Pixels * 3L)
        {
            throw new InvalidOperationException(
                $"결함 기록 {Recipes}장을 옮긴 뒤 {kept / 1_048_576} MB 가 남았습니다");
        }
    }

    private static (IReadOnlyList<DevelopDefectRegionEdit>, IReadOnlyList<DevelopDefectInfraredEdit>) Project(
        DefectRecipeSnapshot recipe)
    {
        if (!DefectRecipeProjector.TryProject(
                recipe,
                out IReadOnlyList<DevelopDefectRegionEdit> regions,
                out IReadOnlyList<DevelopDefectInfraredEdit> infrared,
                out _,
                out _,
                out _,
                out DevelopRequestRefusal refusal))
        {
            throw new InvalidOperationException($"결함 기록을 옮기지 못했습니다: {refusal}");
        }
        return (regions, infrared);
    }

    private static DefectRecipeSnapshot Recipe(params DefectEditItem[] items) =>
        DefectRecipeSnapshot.Create(Guid.NewGuid(), 1UL, null, items);

    private static DefectEditItem Infrared(byte[] rgba, byte[] attenuation) =>
        DefectRecipeSamples.Edit(DefectEditKind.Infrared) with
        {
            BaseSize = new DefectSize(Edge, Edge),
            Clusters =
            [
                new DefectCluster(
                    new DefectRect(0, 0, Edge, Edge),
                    new DefectMask(false, rgba),
                    Edge,
                    Edge,
                    new DefectMask(false, attenuation)),
            ],
        };

    private static DefectEditItem Region(byte[] rgba) =>
        DefectRecipeSamples.Edit(DefectEditKind.Region) with
        {
            BaseSize = new DefectSize(Edge, Edge),
            RegionMask = new DefectMask(false, rgba),
            RegionRoi = new DefectRect(0, 0, Edge, Edge),
            RegionWidth = Edge,
            RegionHeight = Edge,
        };

    private static byte[] Pattern(int length, int seed)
    {
        byte[] bytes = new byte[length];
        for (int index = 0; index < length; ++index)
        {
            bytes[index] = (byte)(((index / 97) * seed) + (index % 5));
        }
        return bytes;
    }
}
