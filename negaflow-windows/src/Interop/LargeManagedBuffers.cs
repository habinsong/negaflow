namespace Negaflow.Interop;

/// <summary>
/// 사진 한 장 크기의 관리 배열을 메모리 한도 안에서 잡고, 다 쓴 것을 제때 돌려받습니다.
/// </summary>
/// <remarks>
/// 이런 배열은 2세대 수집에서만 회수됩니다. 수집기는 남는 메모리가 많으면 서두르지 않아, 사진을
/// 넘기는 동안 버린 표시본과 마스크가 약 1 GB 까지 쌓여 그만큼 캐시 자리를 빼앗았습니다(실측
/// 2026-12-23: 힙 2.2 GB, 수집 뒤 0.9 GB).
/// </remarks>
public static class LargeManagedBuffers
{
    private static readonly RetiredBufferTally Retired = new(
        256L * 1_024 * 1_024,
        static () => GC.CollectionCount(GC.MaxGeneration),
        static () => ThreadPool.UnsafeQueueUserWorkItem(
            static _ => GC.Collect(GC.MaxGeneration, GCCollectionMode.Forced, blocking: false), null));

    /// <summary>자리를 비운 뒤 배열을 잡습니다. 내용은 채워져 있지 않습니다.</summary>
    public static byte[] Allocate(long bytes)
    {
        int length = checked((int)bytes);
        MakeRoom(bytes);
        return GC.AllocateUninitializedArray<byte>(length);
    }

    /// <summary>이 크기를 잡으면 자동 상한을 넘길 때 엔진이 오래된 사진부터 내려놓습니다.</summary>
    public static void MakeRoom(long bytes)
    {
        if (bytes <= 0L)
        {
            return;
        }
        try
        {
            _ = NativeLimits.nf_make_room_v1((ulong)bytes);
        }
        catch (Exception error) when (error is DllNotFoundException or EntryPointNotFoundException)
        {
        }
    }

    /// <summary>더는 쓰지 않는 배열의 크기를 알립니다. 충분히 쌓이면 배경에서 회수합니다.</summary>
    public static void Retire(long bytes) => Retired.Add(bytes);
}

/// <summary>버린 바이트를 세다가 한도에 닿으면 수집을 한 번 부탁합니다.</summary>
internal sealed class RetiredBufferTally(long threshold, Func<int> completedCollections, Action collect)
{
    private readonly Lock gate = new();
    private long pending;
    private int seenCollections;

    internal void Add(long bytes)
    {
        if (bytes <= 0L)
        {
            return;
        }
        lock (gate)
        {
            // 그사이 수집이 돌았으면 앞서 센 것은 이미 회수됐습니다.
            int completed = completedCollections();
            if (completed != seenCollections)
            {
                seenCollections = completed;
                pending = 0L;
            }
            pending += bytes;
            if (pending < threshold)
            {
                return;
            }
            pending = 0L;
        }
        collect();
    }
}
