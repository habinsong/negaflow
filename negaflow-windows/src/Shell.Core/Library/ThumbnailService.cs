using System.Collections.Concurrent;
using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Print;

namespace Negaflow.Shell.Library;

/// <summary>
/// BGRA8 픽셀을 썸네일 JPEG 로 만드는 플랫폼 코덱입니다. Shell.Core 는 WIC 를 참조하지 않으므로
/// 여기만 열어 두고 셸이 채웁니다 — 그래야 이 정책이 XAML 없이 시험됩니다.
/// </summary>
public interface IThumbnailCodec
{
    /// <returns>JPEG 바이트, 인코딩하지 못하면 null. 크기 조정은 하지 않습니다.</returns>
    byte[]? EncodeJpeg(byte[] bgra, int width, int height);
}

/// <summary>
/// 라이브러리 그리드와 필름스트립이 쓰는 썸네일입니다. 메모리 → 디스크 → 현상 순으로 찾고,
/// 만든 것은 디스크에 남겨 다음 실행에서 즉시 복원합니다.
/// </summary>
/// <remarks>
/// <para>
/// 그리드는 프레임 수백 장을 한 번에 요청합니다. 전부 동시에 현상하면 엔진과 IO 가 같이 밀려
/// 창 전체가 멎으므로, macOS 와 같은 폭 3 으로 제한합니다. 같은 프레임의 중복 요청은 하나로
/// 합칩니다.
/// </para>
/// <para>
/// 이미 현상된 프레임은 <see cref="Publish"/> 로 정착 픽셀을 그대로 받습니다. 미리보기가 이미
/// 만든 그림을 썸네일 때문에 다시 현상하지 않기 위해서입니다.
/// </para>
/// </remarks>
public sealed partial class ThumbnailService : IAsyncDisposable
{
    /// <summary>macOS <c>DevelopFrameRenderer.thumbnailMaxDimension</c> 와 같은 값입니다.</summary>
    public const int MaximumDimension = 360;

    private const int MaximumConcurrentRenders = 3;

    private readonly IDevelopExporter exporter;
    private readonly IThumbnailCodec codec;
    private readonly IUiDispatcher dispatcher;
    private readonly ThumbnailDiskCache disk;
    /// <summary>
    /// 썸네일 디스크 캐시의 뿌리입니다. 설정 · 디스크 탭에서 자리를 바꾸면 <b>다음 쓰기부터</b>
    /// 새 자리로 갑니다 — macOS 는 <c>diskStorage.thumbnailsURL</c> 을 쓸 때마다 다시
    /// 계산하므로 재시작을 기다리지 않습니다.
    /// </summary>
    private volatile string root;
    private readonly SemaphoreSlim renderSlots = new(MaximumConcurrentRenders, MaximumConcurrentRenders);
    private readonly ThumbnailMemoryCache memory = new();
    private readonly ThumbnailWorkTracker work = new();
    private readonly ConcurrentDictionary<string, LibraryFrameSnapshot> observedFrames = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, DevelopedPreview> developed = new(StringComparer.Ordinal);

    /// <summary>
    /// macOS <c>FrameCacheManager.residentDevelopedIDs</c>. 이것이 없어서
    /// <see cref="developed"/> 가 한 번 방문한 프레임의 전체 해상도 BGRA 를 <b>영구히</b>
    /// 들고 있었습니다 — 3600×2406 이면 프레임당 34.6MB 라, 사진을 옮겨 다니면 그대로 쌓여
    /// 네이티브 할당이 실패하고 앱이 죽었습니다.
    /// </summary>
    private readonly FrameResidency developedResidency;
    private FrameCachePolicy developedPolicy;
    private long developedByteLimit;
    private readonly Lock cachePolicyGate = new();
    private FrameCachePressureLevel currentPressure;
    private long displayBudgetBytes;

    /// <summary>지금 걸린 갈래입니다. 자동이면 엔진에 0 을 겁니다.</summary>
    private FrameCacheResidencyMode residencyMode = FrameCacheResidencyMode.Automatic;

    /// <summary>현상 미리보기 화소입니다. 인화 판은 360 JPEG 가 아니라 이것을 먼저 씁니다.</summary>
    public readonly record struct DevelopedPreview(
        byte[] Pixels,
        int Width,
        int Height,
        bool Settled)
    {
        internal DevelopedPreviewCacheIdentity? Identity { get; init; }
        internal SoftProofSettings? Proof { get; init; }
        internal ThumbnailCacheIdentity? RecipeIdentity { get; init; }
    }

    public ThumbnailService(
        IDevelopExporter exporter,
        IThumbnailCodec codec,
        IUiDispatcher dispatcher,
        string thumbnailRoot)
    {
        ArgumentNullException.ThrowIfNull(exporter);
        ArgumentNullException.ThrowIfNull(codec);
        ArgumentNullException.ThrowIfNull(dispatcher);
        ArgumentException.ThrowIfNullOrWhiteSpace(thumbnailRoot);

        this.exporter = exporter;
        this.codec = codec;
        this.dispatcher = dispatcher;
        root = thumbnailRoot;
        disk = new ThumbnailDiskCache();
        installedMemoryBytes = InstalledMemoryBytes();
        FrameCacheLimits limits = FrameCacheBudget.AutomaticLimits(installedMemoryBytes);
        developedByteLimit = FrameCacheBudget.DevelopedDisplayBudgetBytes(limits);
        displayBudgetBytes = developedByteLimit;
        developedPolicy = new FrameCachePolicy(limits);
        developedResidency = new FrameResidency(limits.Developed, developedByteLimit);
        ApplyDisplayBudget();
    }

    private readonly ulong installedMemoryBytes;

    /// <summary>이 기계의 설치 메모리입니다. 설정 화면이 자동 한도를 계산할 때 씁니다.</summary>
    public ulong InstalledMemory => installedMemoryBytes;

    /// <summary>
    /// 설정에서 고른 상주 한도를 적용합니다. macOS <c>FrameCacheResidencyStore.onLimitsChange</c>
    /// 가 <c>FrameCacheManager</c> 에 반영하는 자리와 같습니다.
    /// </summary>
    /// <remarks>
    /// <para>
    /// 캐시가 하는 일은 그대로입니다 — **상한만** 바꿉니다. 한도를 낮추면 다음 축출에서
    /// 오래된 프레임부터 내려놓고, 올리면 그만큼 더 담습니다.
    /// </para>
    /// <para>
    /// 상주 캐시는 여기 하나가 아닙니다. 엔진도 디코드한 원본(macOS <c>cleanedRawImage</c>)과
    /// 프리뷰 raw 프록시(macOS <c>developed</c> 몫)를 들고 있고, 그 둘은 <b>설치 메모리만</b>
    /// 보고 예산을 정하고 있었습니다 — 설정에서 무엇을 골라도 엔진 쪽은 그대로였습니다.
    /// 같은 한도를 그쪽에도 겁니다. macOS 는 <c>FrameCacheManager</c> 하나가 두 몫을 함께
    /// 들고 있어 자리가 하나입니다.
    /// </para>
    /// </remarks>
    public void ApplyResidencySettings(FrameCacheResidencySettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        lock (cachePolicyGate)
        {
            residencyMode = settings.Mode;
            FrameCacheLimits limits = settings.EffectiveLimits(installedMemoryBytes);
            displayBudgetBytes = FrameCacheBudget.DevelopedDisplayBudgetBytes(limits);
            developedPolicy = new FrameCachePolicy(limits);
            NativeResidencyLimitsApplied = ApplyEngineLimits(
                residencyMode, developedPolicy.LimitsFor(currentPressure),
                clampedByPressure: currentPressure != FrameCachePressureLevel.Normal);
            ApplyDisplayBudget();
        }
    }

    /// <summary>
    /// 엔진에 한도를 겁니다. <b>자동이면 0 을 겁니다</b> — 0 이 "엔진이 알아서" 입니다.
    /// </summary>
    /// <remarks>
    /// 앞 판은 자동 모드에서도 셸이 계산한 장수(이 기계에서 16 / 32)를 그대로 밀어 넣었습니다.
    /// 엔진은 0 이 아니면 <b>사용자가 고른 값</b>으로 보고 `장수 × 190MB` 로만 예산을 잡습니다 —
    /// 그 길에는 "프로세스 private 에서 캐시 몫을 뺀 간접비" 차감이 없습니다. 그래서 코드·
    /// 런타임·WinUI·D3D11 스테이징 몫이 예산 밖에 그대로 남았고, 실측으로 설치 앱이
    /// 8,480MB(=16×190 + 32×170) 에 간접비를 더해 9.5GB 를 넘겼습니다.
    ///
    /// 압력이 올라갔을 때는 자동이라도 <b>줄인 장수</b>를 겁니다. 그것은 자동값보다 낮추는
    /// 명시적 지시라 "엔진이 알아서" 와 다릅니다.
    /// </remarks>
    private static bool ApplyEngineLimits(
        FrameCacheResidencyMode mode,
        FrameCacheLimits limits,
        bool clampedByPressure = false) =>
        FrameCacheLimitsBridge.Apply(
            mode == FrameCacheResidencyMode.Automatic && !clampedByPressure
                ? 0
                : limits.CleanedRaw,
            mode == FrameCacheResidencyMode.Automatic && !clampedByPressure
                ? 0
                : limits.Developed);

    /// <summary>
    /// 엔진 캐시에도 한도를 걸었는지입니다. 엔진을 못 부르면 엔진은 자동 예산으로 계속 돕니다 —
    /// 진단이 "설정이 엔진까지 갔는가" 를 확인할 수 있게 남깁니다.
    /// </summary>
    public bool NativeResidencyLimitsApplied { get; private set; }

    /// <summary>썸네일이 새로 준비됐을 때 UI 스레드에서 불립니다. 인자는 frame id 입니다.</summary>
    public event Action<string>? ThumbnailReady;

    /// <summary>이미 들고 있는 썸네일 JPEG 입니다. 없으면 null 이며 렌더를 시작하지 않습니다.</summary>
    public byte[]? TryGet(string frameId) =>
        memory.TryGetValue(frameId, out var entry) ? entry.Jpeg : null;

    /// <summary>
    /// 메모리에 없으면 <b>디스크를 그 자리에서</b> 봅니다. 있으면 메모리에도 올립니다.
    /// </summary>
    /// <remarks>
    /// **앱을 켤 때마다 첫 화면이 비었다가 채워지던 자리입니다.**
    ///
    /// 화면을 채우는 쪽은 메모리 캐시만 보고, 없으면 <see cref="Request"/> 로 넘겼습니다.
    /// 다시 켠 직후에는 메모리가 비어 있으므로 <b>디스크에 멀쩡히 있는 썸네일도</b> 스레드풀로
    /// 넘어갔다가 다시 UI 로 돌아오는 왕복을 거쳤고, 그 왕복이 눈에 보이는 "로딩" 이었습니다.
    /// 실측으로 확인했습니다 - 프레임 70 장이 모두 디스크에 있는데도 그랬습니다.
    ///
    /// 20KB 짜리 파일 하나를 읽는 값이라, 왕복을 없애는 편이 언제나 쌉니다. 격자는 눈에 보이는
    /// 칸만 채우므로 한 번에 읽는 수도 화면 하나만큼입니다.
    /// </remarks>
    /// <summary>메모리에 들고 있는 썸네일 수입니다. 계측용입니다.</summary>
    public int MemoryCount => memory.Count;

    public byte[]? TryGetOrLoad(string frameId)
    {
        ArgumentException.ThrowIfNullOrEmpty(frameId);
        if (memory.TryGetValue(frameId, out var entry)) { return entry.Jpeg; }
        var ticket = work.Observe(frameId);
        var cached = LoadEntry(frameId);
        if (cached is null) { return null; }
        return work.Publish(ticket, () => StoreThumbnailMemory(frameId, cached)) ? cached.Jpeg : null;
    }

    public byte[]? TryGetOrLoad(LibraryFrameSnapshot frame)
    {
        ObserveFrame(frame);
        var jpeg = TryGetOrLoad(frame.Id);
        // 구형/오프라인 캐시는 표시용이며 현재 recipe의 성공으로 취급하지 않습니다.
        Request(frame);
        return jpeg;
    }

    /// <summary>지금 값으로 그린 썸네일만 줍니다. 옛 그림이면 null 입니다.</summary>
    public byte[]? TryGetCurrent(LibraryFrameSnapshot frame)
    {
        ObserveFrame(frame);
        return TryGetOrLoad(frame.Id) is not null && memory.TryGetValue(frame.Id, out ThumbnailCacheEntry? entry) &&
            ThumbnailCacheIdentity.Create(frame)?.Accepts(entry.Identity) == true ? entry.Jpeg : null;
    }

    public static bool MatchesRecipe(LibraryFrameSnapshot left, LibraryFrameSnapshot right) =>
        ThumbnailCacheIdentity.Create(left) is { } identity && identity == ThumbnailCacheIdentity.Create(right);

    public void ObserveFrame(LibraryFrameSnapshot frame)
    {
        observedFrames[frame.Id] = frame;
        work.Observe(frame.Id, ThumbnailCacheIdentity.Create(frame), updateIdentity: true);
    }

    /// <summary>편집된 사진의 썸네일을 다시 맞춥니다. 그대로인 사진은 같은 객체로 옵니다.</summary>
    public void RefreshRecipes(IReadOnlyList<LibraryFrameSnapshot> frames)
    {
        foreach (var frame in frames)
        {
            if (observedFrames.TryGetValue(frame.Id, out var previous) && !ReferenceEquals(previous, frame))
            { Request(frame, afterEdit: true); }
        }
    }

    private ThumbnailCacheEntry? LoadEntry(string frameId) =>
        ThumbnailDiskCache.LoadEntry(PathFor(frameId)) ??
        ThumbnailDiskCache.LoadEntry(Path.ChangeExtension(PathFor(frameId), ".jpg"));

    /// <summary>
    /// 썸네일을 확보합니다. 이미 있으면 아무 일도 하지 않고, 없으면 디스크를 거쳐 현상까지
    /// 갑니다. 준비되면 <see cref="ThumbnailReady"/> 가 UI 스레드에서 불립니다.
    /// </summary>
    public void Request(LibraryFrameSnapshot frame) => Request(frame, afterEdit: false);

    private void Request(LibraryFrameSnapshot frame, bool afterEdit)
    {
        ArgumentNullException.ThrowIfNull(frame);
        ObserveFrame(frame);
        var ticket = work.Observe(frame.Id);
        if (memory.TryGetValue(frame.Id, out var cached) && ticket.Identity?.Accepts(cached.Identity) == true) { return; }
        _ = work.Run(ticket, "thumbnail", "load", () => ProduceAsync(frame, ticket, afterEdit));
    }

    /// <summary>
    /// 미리보기가 정착한 픽셀을 그대로 썸네일로 삼습니다. 같은 그림을 다시 현상하지 않으려는
    /// 것이고, 라이브러리 카드가 현상 결과를 곧바로 따라가게 하는 자리이기도 합니다.
    /// </summary>
    public void Publish(string frameId, ReadOnlySpan<byte> bgra, int width, int height)
    {
        ArgumentException.ThrowIfNullOrEmpty(frameId);
        if (width <= 0 || height <= 0 || bgra.Length < (long)width * height * 4)
        {
            return;
        }
        // 줄이는 것만 여기서 합니다. 호출자는 UI 스레드이고 원본 버퍼는 재사용되므로, 압축까지
        // 기다리게 하지 않고 작아진 복사본만 워커로 넘깁니다.
        byte[] reduced = ThumbnailScaler.Reduce(
            bgra, width, height, MaximumDimension, out int reducedWidth, out int reducedHeight);
        var ticket = work.Observe(frameId, replace: true);
        _ = work.Run(ticket, "thumbnail", "publish", () =>
        {
            if (work.Matches(ticket) && codec.EncodeJpeg(reduced, reducedWidth, reducedHeight) is { } jpeg)
            { Store(ticket, jpeg); }
            return Task.CompletedTask;
        });
    }

    /// <summary>
    /// macOS <c>developFrame(frame, preserveThumbnail: false)</c> — 현상 설정이 바뀐 프레임을
    /// 다시 현상해 썸네일을 갈아 끼웁니다.
    /// </summary>
    /// <remarks>
    /// <para>
    /// <see cref="Request"/> 와 다른 점이 둘입니다. 첫째, 이미 들고 있어도 그냥 지나가지 않고
    /// <b>반드시</b> 다시 그립니다 — 폴더 일괄 적용 뒤에도 썸네일이 옛 그림 그대로였던 원인이
    /// 여기였습니다. 둘째, 디스크에 남은 예전 정착본을 <b>읽지 않습니다.</b> 그것도 옛 설정으로
    /// 만든 그림이기 때문입니다.
    /// </para>
    /// <para>
    /// 메모리에 있는 옛 썸네일은 새 것이 나올 때까지 그대로 둡니다. macOS 도 카드를 비우지 않고
    /// 결과가 오면 덮어씁니다. 다 만든 뒤 <see cref="Store"/> 가 메모리와 디스크를 함께 갈아
    /// 끼우므로 디스크 큐에서도 지우기·쓰기가 순서대로 처리됩니다.
    /// </para>
    /// <para>
    /// 기다릴 수 있게 열어 둔 이유는 폴더 일괄 적용이 macOS 처럼 <b>실제 현상</b>에 맞춰 진행률을
    /// 내야 하기 때문입니다. 동시 개수는 <see cref="MaximumConcurrentRenders"/> 로 묶여 있어
    /// macOS <c>maxConcurrentDevelopments</c> 와 같습니다.
    /// </para>
    /// </remarks>
    public async Task<bool> RerenderAsync(LibraryFrameSnapshot frame, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(frame);
        observedFrames[frame.Id] = frame;
        var ticket = work.Observe(frame.Id, ThumbnailCacheIdentity.Create(frame), replace: true, updateIdentity: true);
        work.Publish(ticket, () => { EvictDeveloped(frame.Id); developedResidency.Remove(frame.Id); });
        bool published = false;
        await work.Run(ticket, "thumbnail", "render", async () =>
        {
            if (!frame.CanDevelop) { return; }
            await Develop.ForegroundRenderGate.WaitForIdleAsync(cancellationToken).ConfigureAwait(false);
            await renderSlots.WaitAsync(cancellationToken).ConfigureAwait(false);
            try
            {
                if (!work.Matches(ticket)) { return; }
                var jpeg = Render(frame);
                cancellationToken.ThrowIfCancellationRequested();
                if (jpeg is not null) { published = Store(ticket, jpeg); }
            }
            finally { renderSlots.Release(); }
        }).ConfigureAwait(false);
        return published;
    }

    /// <summary>프레임이 라이브러리에서 사라질 때 메모리와 디스크 양쪽에서 지웁니다.</summary>
    public void Invalidate(string frameId)
    {
        ArgumentException.ThrowIfNullOrEmpty(frameId);
        Diagnostics.StartupTrace.Mark($"thumbnail invalidate {frameId}");
        work.Invalidate(frameId, () =>
        {
            observedFrames.TryRemove(frameId, out _);
            memory.TryRemove(frameId, out _);
            EvictDeveloped(frameId);
            developedResidency.Remove(frameId);
            disk.Remove(frameId, PathFor(frameId));
            disk.Remove(frameId, Path.ChangeExtension(PathFor(frameId), ".jpg"));
        });
    }

    /// <summary>디스크 캐시를 통째로 지웁니다. 메모리에 올라온 것은 그대로 쓰입니다.</summary>
    public async Task ClearDiskCacheAsync()
    {
        await disk.ClearAsync(root).ConfigureAwait(false);
    }

    public long DiskCacheSizeBytes() =>
        ThumbnailDiskCache.DirectorySize(root);

    public async Task WaitUntilIdleAsync()
    {
        await work.DrainAsync().ConfigureAwait(false);
        await disk.WaitUntilIdleAsync().ConfigureAwait(false);
    }

    /// <summary>
    /// 설정 · 디스크 탭이 정한 썸네일 자리를 겁니다. 앞 자리에 쌓인 것은 그대로 둡니다 —
    /// 캐시이므로 원본에서 다시 만들어집니다.
    /// </summary>
    public void ApplyThumbnailRoot(string thumbnailRoot)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(thumbnailRoot);
        root = thumbnailRoot;
    }

    public async ValueTask DisposeAsync()
    {
        await work.DrainAsync(stop: true).ConfigureAwait(false);
        await disk.DisposeAsync().ConfigureAwait(false);
        renderSlots.Dispose();
        lock (cachePolicyGate)
        {
            memory.Clear();
            observedFrames.Clear();
            developed.Clear();
            developedResidency.Clear();
            _ = DisplayCacheBudgetBridge.Sync(0);
        }
    }

    /// <summary>
    /// 보고 있는 사진을 고치면 그 정착본이 곧 썸네일이 됩니다. 정착본이 화면 스레드에 닿기 전에
    /// 여기서 먼저 시작하면 같은 그림을 한 번 더 현상하고, 그 렌더가 다음 편집과 겹칩니다.
    /// </summary>
    private async Task WaitForSettledPreviewAsync(ThumbnailWorkTracker.Ticket ticket)
    {
        do
        {
            await Develop.ForegroundRenderGate.WaitForIdleAsync().ConfigureAwait(false);
            await Task.Delay(SettledHandoffMilliseconds).ConfigureAwait(false);
        }
        while (work.Matches(ticket) && Develop.ForegroundRenderGate.IsBusy);
    }

    private const int SettledHandoffMilliseconds = 120;

    private async Task ProduceAsync(
        LibraryFrameSnapshot frame,
        ThumbnailWorkTracker.Ticket ticket,
        bool afterEdit)
    {
        if (afterEdit)
        {
            await WaitForSettledPreviewAsync(ticket).ConfigureAwait(false);
        }
        // 디스크에 남은 것은 이전 실행의 정착본입니다. 슬롯을 잡기 전에 먼저 봅니다 — 재실행
        // 직후 그리드가 회색으로 남아 있지 않게 하는 것이 여기서 가장 중요합니다.
        if (!work.Matches(ticket)) { return; }
        if (LoadEntry(frame.Id) is { } cached && ticket.Identity?.Accepts(cached.Identity) == true)
        {
            if (work.Publish(ticket, () => StoreThumbnailMemory(frame.Id, cached))) { RaiseReady(ticket, cached); }
            return;
        }
        if (!frame.CanDevelop)
        {
            return;
        }

        await Develop.ForegroundRenderGate.WaitForIdleAsync().ConfigureAwait(false);
        await renderSlots.WaitAsync().ConfigureAwait(false);
        try
        {
            if (!work.Matches(ticket) || Render(frame) is not { } jpeg)
            {
                return;
            }
            Store(ticket, jpeg);
        }
        finally
        {
            renderSlots.Release();
        }
    }

    private byte[]? Render(LibraryFrameSnapshot frame)
    {
        // 회귀 감시. 네이티브 디코더는 STA 에서 `com_apartment_mismatch` 로 거부하므로,
        // 여기로 STA 스레드가 들어오면 그 자체가 결함입니다.
        if (ThumbnailTrace.IsEnabled &&
            Thread.CurrentThread.GetApartmentState() == ApartmentState.STA)
        {
            ThumbnailTrace.Write(
                $"render STA-THREAD {Path.GetFileName(frame.SourcePath)} " +
                "— 네이티브 디코더는 MTA 를 요구합니다");
        }
        // 미리보기는 파일을 쓰지 않지만 요청 팩토리는 목적지를 요구합니다. 네이티브가 무시합니다.
        string unusedDestination = Path.ChangeExtension(frame.SourcePath, ".thumbnail.png");
        DevelopRequestResult built = DevelopRequestFactory.Create(frame, unusedDestination);
        if (built.Request is not { } request)
        {
            ThumbnailTrace.Write(
                $"render REFUSED {built.Refusal} {Path.GetFileName(frame.SourcePath)} " +
                $"signal={frame.Route.SourceSignalKind} film={frame.Route.FilmType} " +
                $"look={frame.Route.FilmLookSource} baseMode={frame.Base.Mode} " +
                $"stock={frame.Base.FilmStockDminId ?? "-"} manual={(frame.ManualBase is null ? "none" : "set")}");
            return null;
        }

        byte[] pixels = new byte[MaximumDimension * MaximumDimension * 4];
        try
        {
            // 썸네일은 백그라운드 채움입니다. 화면용 렌더처럼 디코드 결과(장당 138~277 MB)를
            // 캐시에 남기면, 썸네일을 다시 만드는 동안 캐시가 상한(이 기계 6 GB 남짓)까지 찹니다.
            // 화소는 같습니다 - 남기지만 않습니다.
            DevelopExportResult result = exporter is NativeDevelopExporterAdapter native
                ? native.PreviewBackground(request, MaximumDimension, MaximumDimension, pixels)
                : exporter.Preview(
                    request,
                    MaximumDimension,
                    MaximumDimension,
                    pixels);
            if (!result.Succeeded || result.Cancelled || result.ImageWidth == 0U || result.ImageHeight == 0U ||
                result.ImageWidth > MaximumDimension || result.ImageHeight > MaximumDimension)
            {
                ThumbnailTrace.Write(
                    $"render NATIVE-FAIL {Path.GetFileName(frame.SourcePath)} " +
                    $"stage={result.FailedStage} {result.FailureName} " +
                    $"{result.ImageWidth}x{result.ImageHeight} cancelled={result.Cancelled}");
                return null;
            }
            return codec.EncodeJpeg(pixels, (int)result.ImageWidth, (int)result.ImageHeight);
        }
        catch (Exception error) when (error is not OperationCanceledException)
        {
            // 한 장이 실패해도 그리드 전체가 멈추지는 않습니다. 카드는 자리표시자로 남습니다.
            return null;
        }
    }

    private bool Store(ThumbnailWorkTracker.Ticket ticket, byte[] jpeg)
    {
        if (observedFrames.TryGetValue(ticket.FrameId, out var frame) &&
            ticket.Identity is { } identity && identity != ThumbnailCacheIdentity.Create(frame)) { return false; }
        byte[] payload = ThumbnailCachePayload.Encode(jpeg, ticket.Identity);
        if (work.Publish(ticket, () =>
            {
                StoreThumbnailMemory(ticket.FrameId, new(jpeg, ticket.Identity));
                disk.Store(ticket.FrameId, PathFor(ticket.FrameId), payload);
            })) { RaiseReady(ticket, new(jpeg, ticket.Identity)); return true; }
        return false;
    }

    private void RaiseReady(ThumbnailWorkTracker.Ticket ticket, ThumbnailCacheEntry? entry = null)
    {
        void PublishReady()
        {
            if (entry is null)
            {
                if (work.Matches(ticket)) { ThumbnailReady?.Invoke(ticket.FrameId); }
                return;
            }
            if (!work.Publish(ticket, () => memory.BeginDelivery(ticket.FrameId, entry))) { return; }
            try { ThumbnailReady?.Invoke(ticket.FrameId); }
            finally { memory.EndDelivery(ticket.FrameId); }
        }
        if (dispatcher.HasThreadAccess) { PublishReady(); }
        else { _ = dispatcher.TryEnqueue(PublishReady); }
    }

    /// <summary>
    /// <c>&lt;root&gt;/&lt;앞 두 글자&gt;/&lt;id&gt;.jpg</c>. 한 폴더에 수만 개가 쌓이면 탐색기와
    /// 열거가 같이 느려지므로 앞 두 글자로 흩습니다.
    /// </summary>
    private string PathFor(string frameId)
    {
        string safe = Sanitize(frameId);
        string shard = safe.Length >= 2 ? safe[..2] : "__";
        return Path.Combine(root, shard, safe + ".thumb");
    }

    private static string Sanitize(string value)
    {
        Span<char> buffer = value.Length <= 128 ? stackalloc char[value.Length] : new char[value.Length];
        for (int index = 0; index < value.Length; ++index)
        {
            char character = value[index];
            buffer[index] = char.IsAsciiLetterOrDigit(character) || character is '-' or '_'
                ? character
                : '_';
        }
        return new string(buffer);
    }
}
