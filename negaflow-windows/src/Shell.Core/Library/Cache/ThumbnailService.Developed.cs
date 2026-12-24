using System.Collections.Concurrent;
using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Print;

namespace Negaflow.Shell.Library;

/// <summary>현상 미리보기 화소 몫입니다. 썸네일 JPEG 몫과 같은 서비스가 함께 들고 있습니다.</summary>
public sealed partial class ThumbnailService
{
    public static DevelopedPreviewCacheIdentity? CaptureDevelopedCacheIdentity(
        LibraryFrameSnapshot frame) =>
        DevelopedPreviewCacheIdentityFactory.TryCreate(frame, out var identity)
            ? identity
            : null;

    /// <summary>
    /// 현상 워크스페이스가 그린 미리보기입니다. 인화는 이 화소를 먼저 쓰고, 없으면
    /// 360 JPEG 로 자리를 채웁니다.
    /// </summary>
    public bool TryGetDeveloped(string frameId, out DevelopedPreview preview) => TryGetForProof(frameId, null, out preview);

    internal bool TryGetForProof(string frameId, SoftProofSettings? proof, out DevelopedPreview preview)
    {
        if (developed.TryGetValue(frameId, out preview) && Same(preview.Proof, proof)) { return true; }
        preview = default;
        return false;
    }

    /// <summary>원본·레시피·엔진 identity가 현재와 같은 상주 정착본만 돌려줍니다.</summary>
    /// <remarks>
    /// 예전에는 여기서 못 찾으면 디스크 캐시(<c>Cache\DevelopedPreviews</c>)까지 뒤졌습니다.
    /// 그 캐시는 맥에 없는 Windows 창작이라 걷어냈습니다 — macOS 가 디스크에 두는 것은
    /// 썸네일 · Cleaned Raw · Scan Previews 뿐이고, 현상 프리뷰는 <c>ScanFrame.developedImage</c>
    /// 로 <b>메모리에만</b> 삽니다. 여기 남은 것이 그 자리입니다.
    /// </remarks>
    public bool TryGetDeveloped(LibraryFrameSnapshot frame, out DevelopedPreview preview) =>
        TryGetDeveloped(frame, null, out preview);

    public bool TryGetPrintDeveloped(LibraryFrameSnapshot frame, out DevelopedPreview preview) =>
        TryGetDeveloped(frame, PrintProof, out preview);

    private bool TryGetDeveloped(LibraryFrameSnapshot frame, SoftProofSettings? proof, out DevelopedPreview preview)
    {
        ArgumentNullException.ThrowIfNull(frame);
        preview = default;
        if (!DevelopedPreviewCacheIdentityFactory.TryCreate(frame, out var expected)) { return false; }
        if (developed.TryGetValue(frame.Id, out var resident) && resident.Identity is { } identity && identity.Matches(expected))
        {
            if (!Same(resident.Proof, proof)) { return false; }
            preview = resident;
            return true;
        }
        // 오래된 요청의 조회가 새 recipe의 캐시를 지우지 않습니다. 상주 한도가 회수합니다.
        return false;
    }

    /// <summary>
    /// macOS <c>ScanFrame.developedImage</c> 자리입니다. 미리보기 버퍼는 다음 렌더가
    /// 덮어쓰므로 여기서 복사합니다.
    /// </summary>
    public void RememberDeveloped(
        string frameId,
        ReadOnlySpan<byte> bgra,
        int width,
        int height,
        bool settled)
    {
        ArgumentException.ThrowIfNullOrEmpty(frameId);
        long required = (long)width * height * 4;
        if (width <= 0 || height <= 0 || required > int.MaxValue || bgra.Length < required)
        {
            return;
        }
        int bytes = (int)required;
        var ticket = work.Observe(frameId);
        var preview = new DevelopedPreview(CopyPixels(bgra[..bytes]), width, height, settled);
        work.Publish(ticket, () => RememberResident(frameId, preview, null));
    }

    public void RememberDeveloped(
        LibraryFrameSnapshot frame,
        ReadOnlySpan<byte> bgra,
        int width,
        int height,
        bool settled,
        DevelopedPreviewCacheIdentity? renderedIdentity)
    {
        ArgumentNullException.ThrowIfNull(frame);
        long required = (long)width * height * 4;
        if (width <= 0 || height <= 0 || required > int.MaxValue || bgra.Length < required)
        {
            return;
        }
        int bytes = (int)required;

        var identity = ThumbnailCacheIdentity.Create(frame);
        if (work.Knows(frame.Id) && work.Observe(frame.Id).Identity is { } desired && desired != identity) { return; }
        ObserveFrame(frame);
        var ticket = work.Observe(frame.Id);
        var preview = new DevelopedPreview(CopyPixels(bgra[..bytes]), width, height, settled);
        if (renderedIdentity is not null &&
            (!DevelopedPreviewCacheIdentityFactory.TryCreate(frame, out var current) || !renderedIdentity.Matches(current))) { return; }
        work.Publish(ticket, () => RememberResident(frame.Id, preview, renderedIdentity));
    }

    /// <summary>macOS <c>selectedFrameID</c> — 보고 있는 사진은 축출하지 않습니다.</summary>
    public string? SelectedFrameId
    {
        get => developedResidency.SelectedFrameId;
        set => developedResidency.SelectedFrameId = value;
    }

    /// <summary>
    /// 이 캐시를 엔진의 <b>프로세스 예산</b>에 붙입니다. 지금 상주량을 알리고 쓸 수 있는
    /// 바이트를 받아 FIFO 한도에 겁니다.
    /// </summary>
    /// <remarks>
    /// 이 캐시는 엔진 밖에 있지만 같은 프로세스의 같은 상한을 나눠 씁니다. 붙이지 않으면
    /// 이 몫이 "캐시가 아닌 몫"으로 잡혀 네이티브 캐시만 굶고, 이쪽은 간접비가 늘어도 줄지
    /// 않습니다 — 실측으로 설치 앱이 9.7GB 까지 갔고 그때 이 캐시가 520MB 였습니다.
    ///
    /// 엔진을 못 부르면 <b>손대지 않습니다.</b> 설정에서 고른 장수에서 나온 값이 그대로
    /// 남습니다 — 캐시 상한 하나 때문에 앱을 세우지 않습니다.
    /// </remarks>
    private void SyncDisplayCacheBudget()
    {
        lock (cachePolicyGate)
        {
            Negaflow.Shell.Diagnostics.MemoryBudgetLog.Sample("developed");
            if (DisplayCacheBudgetBridge.Sync(DevelopedResidentBytes() + memory.ResidentBytes) is { } budget)
            {
                displayBudgetBytes = budget > long.MaxValue ? long.MaxValue : (long)budget;
            }
            ApplyDisplayBudget();
            _ = DisplayCacheBudgetBridge.Sync(DevelopedResidentBytes() + memory.ResidentBytes);
        }
    }

    // JPEG는 managed 표시본 몫의 1/8 안에서 보관하고 나머지는 BGRA에 줍니다.
    private void ApplyDisplayBudget()
    {
        long jpegBudget = currentPressure switch
        {
            FrameCachePressureLevel.Critical => 0L,
            FrameCachePressureLevel.Warning => displayBudgetBytes / 32L,
            _ => displayBudgetBytes / 8L,
        };
        memory.SetLimit(jpegBudget);
        developedByteLimit = Math.Max(1L, displayBudgetBytes - memory.ResidentBytes);
        developedResidency.SetLimits(
            developedPolicy.LimitsFor(currentPressure).Developed, developedByteLimit, EvictDeveloped);
    }

    private void StoreThumbnailMemory(string id, ThumbnailCacheEntry entry)
    {
        lock (cachePolicyGate)
        {
            memory.Store(id, entry);
            SyncDisplayCacheBudget();
        }
    }

    internal long ThumbnailResidentBytes => memory.ResidentBytes;

    /// <summary>지금 상주 중인 현상본 화소 바이트입니다. 시험이 축출을 확인하는 자리입니다.</summary>
    public long DevelopedResidentBytes()
    {
        long total = 0;
        foreach (DevelopedPreview preview in developed.Values)
        {
            total += preview.Pixels.LongLength;
        }
        return total;
    }

    /// <summary>지금 걸린 developed FIFO 한도입니다 - 장수와 바이트 둘 다입니다.</summary>
    public (int Frames, long Bytes) DevelopedLimits()
        => (developedResidency.Limit, developedResidency.ByteLimit);

    /// <summary>FIFO 가 지금 들고 있는 현상본 장수입니다.</summary>
    public int DevelopedResidentCount => developedResidency.Count;

    /// <summary>
    /// 지금 걸린 한도에서 <b>보고 있는 사진 말고</b> 더 들고 있을 수 있는 정착본 장수입니다.
    /// </summary>
    /// <remarks>
    /// <para>
    /// 한도는 설정 · 메모리의 프레임 캐시(자동/수동)에서 옵니다 —
    /// <see cref="FrameCacheResidencySettings.EffectiveLimits"/> 가 정하고
    /// <see cref="ApplyResidencySettings"/> 가 FIFO 에 겁니다. 여기는 그 값을 읽기만 합니다.
    /// </para>
    /// <para>
    /// 이웃 예열이 이 수를 넘겨 채우면 <b>자기가 넣은 것을 자기가 밀어냅니다.</b> FIFO 는
    /// 앞(가장 오래된)부터 내보내므로, 한도가 3인데 이웃 4장을 밀어 넣으면 먼저 넣은 이웃이
    /// 그대로 나가고 디코딩만 두 번 한 셈이 됩니다. 그래서 예열은 이 수만큼만 갑니다.
    /// </para>
    /// <para>
    /// 장수와 바이트 두 한도를 함께 봅니다 — 68MP 스캔 한 장의 표시본이 35MB 라
    /// 장수는 남아도 바이트가 먼저 차는 기계가 있습니다. <paramref name="bytesPerFrame"/>
    /// 은 지금 보고 있는 사진의 표시본 크기를 넘겨받아 이웃도 그만하다고 봅니다 — 같은
    /// 상자로 현상하므로 실제로 비슷합니다. 0 이면 장수만 봅니다.
    /// </para>
    /// </remarks>
    public int SpareDevelopedSlots(long bytesPerFrame)
    {
        (int frames, long bytes) = DevelopedLimits();
        // 보고 있는 사진이 한 자리를 씁니다. macOS `trimDeveloped` 도 그 자리는
        // `selectedFrameID` 로 지켜 주므로 나머지가 이웃 몫입니다.
        int slots = frames - 1;
        if (slots <= 0)
        {
            return 0;
        }
        if (bytesPerFrame <= 0L)
        {
            return slots;
        }
        long spareBytes = bytes - bytesPerFrame;
        if (spareBytes < bytesPerFrame)
        {
            return 0;
        }
        return (int)Math.Min(slots, spareBytes / bytesPerFrame);
    }

    /// <summary>Windows 메모리 압력 알림을 실제 developed FIFO 한도에 반영합니다.</summary>
    public void ApplyMemoryPressure(FrameCachePressureLevel pressure)
    {
        lock (cachePolicyGate)
        {
            currentPressure = pressure;
            NativeResidencyLimitsApplied = ApplyEngineLimits(
                residencyMode, developedPolicy.LimitsFor(pressure),
                clampedByPressure: pressure != FrameCachePressureLevel.Normal);
            displayBudgetBytes = FrameCacheBudget.DevelopedDisplayBudgetBytes(developedPolicy.NormalLimits);
            SyncDisplayCacheBudget();
        }
    }

    /// <summary>
    /// <see cref="RememberDeveloped"/> 가 이미 만든 <b>사본</b>에서 썸네일을 만듭니다.
    /// </summary>
    /// <remarks>
    /// <see cref="Publish"/> 는 호출자(UI 스레드)의 공유 버퍼를 읽어야 해서 866만 화소
    /// 축소를 UI 스레드에서 했습니다. 사본은 우리 것이므로 축소까지 워커로 넘길 수 있습니다.
    /// </remarks>
    public void PublishFromDeveloped(string frameId)
    {
        ArgumentException.ThrowIfNullOrEmpty(frameId);
        if (!TryGetDeveloped(frameId, out var preview)) { return; }
        var ticket = work.Observe(frameId, replace: true);
        _ = work.Run(ticket, "thumbnail", "developed", () =>
        {
            if (!work.Matches(ticket)) { return Task.CompletedTask; }
            byte[] reduced = ThumbnailScaler.Reduce(preview.Pixels, preview.Width, preview.Height,
                MaximumDimension, out int width, out int height);
            if (codec.EncodeJpeg(reduced, width, height) is { } jpeg) { Store(ticket, jpeg); }
            return Task.CompletedTask;
        });
    }

    private void EvictDeveloped(string frameId)
    {
        if (developed.TryRemove(frameId, out DevelopedPreview evicted))
        {
            LargeManagedBuffers.Retire(evicted.Pixels.LongLength);
        }
    }

    private static byte[] CopyPixels(ReadOnlySpan<byte> bgra)
    {
        byte[] copy = LargeManagedBuffers.Allocate(bgra.Length);
        bgra.CopyTo(copy);
        return copy;
    }

    private void RememberResident(string frameId, DevelopedPreview preview, DevelopedPreviewCacheIdentity? identity)
    {
        var recipeIdentity = work.Observe(frameId).Identity;
        lock (cachePolicyGate)
        {
            if (developed.TryGetValue(frameId, out DevelopedPreview replaced))
            {
                LargeManagedBuffers.Retire(replaced.Pixels.LongLength);
            }
            developed[frameId] = preview with { Identity = identity, RecipeIdentity = recipeIdentity };
            SyncDisplayCacheBudget();
            developedResidency.MarkResident(frameId, preview.Pixels.LongLength, EvictDeveloped);
            _ = DisplayCacheBudgetBridge.Sync(DevelopedResidentBytes() + memory.ResidentBytes);
        }
    }

    private static ulong InstalledMemoryBytes()
    {
        long installed = GC.GetGCMemoryInfo().TotalAvailableMemoryBytes;
        return installed > 0 ? (ulong)installed : 0UL;
    }

    /// <summary>
    /// macOS <c>preparePrintPackageDisplayPreview</c> — 칸이 현재 래스터보다 크면
    /// 표시 크기로 현상본을 올립니다. 360 썸네일을 확대해 깨지지 않게 하려는 것입니다.
    /// </summary>
    /// <summary>
    /// 인화 미리보기가 걸어 둔 프루프입니다. macOS 는 인화 작업공간에서만
    /// <c>cPrintSoftProofSettings</c> 를 씁니다 — 여기 값이 있으면 현상본이 그 프로파일로
    /// 나오고, 색영역 경고도 ICM 이 판정해 표시합니다.
    /// </summary>
    public SoftProofSettings? PrintProof { get; private set; }

    /// <summary>
    /// 프루프를 갈아 끼웁니다. 값이 달라지면 현상본을 버려 다음 그리기에서 다시 만듭니다.
    /// </summary>
    private readonly Lock proofGate = new();
    private long proofRevision;
    public bool SetPrintProof(SoftProofSettings? proof)
    {
        proof = EffectiveProof(proof);
        lock (proofGate)
        {
            if (Same(PrintProof, proof)) { return false; }
            PrintProof = proof;
            proofRevision++;
            foreach (var pair in developed)
            {
                if (pair.Value.Proof is null) { continue; }
                EvictDeveloped(pair.Key);
                developedResidency.Remove(pair.Key);
            }
            return true;
        }
    }
    private static SoftProofSettings? EffectiveProof(SoftProofSettings? proof) =>
        proof is { IsEnabled: true } or { WarnOutOfGamut: true } ? proof : null;

    private static bool Same(SoftProofSettings? left, SoftProofSettings? right)
    {
        left = EffectiveProof(left); right = EffectiveProof(right);
        if (left is null || right is null)
        {
            return left is null && right is null;
        }
        return left.IsEnabled == right.IsEnabled &&
            left.Simulation == right.Simulation &&
            left.WarnOutOfGamut == right.WarnOutOfGamut &&
            Math.Abs(left.PaperWhite.Red - right.PaperWhite.Red) < 1e-6 &&
            Math.Abs(left.PaperWhite.Green - right.PaperWhite.Green) < 1e-6 &&
            Math.Abs(left.PaperWhite.Blue - right.PaperWhite.Blue) < 1e-6 &&
            Math.Abs(left.BlackInk.Red - right.BlackInk.Red) < 1e-6 &&
            Math.Abs(left.BlackInk.Green - right.BlackInk.Green) < 1e-6 &&
            Math.Abs(left.BlackInk.Blue - right.BlackInk.Blue) < 1e-6;
    }

    public void RequestDeveloped(LibraryFrameSnapshot frame, int maxDimension)
    {
        ArgumentNullException.ThrowIfNull(frame);
        if (maxDimension <= 0) { return; }
        ObserveFrame(frame);
        if (TryGetPrintDeveloped(frame, out var existing) &&
            !PrintPreviewResolution.NeedsUpgrade((int)PrintPreviewResolution.PixelDimension(existing.Width, existing.Height), maxDimension)) { return; }
        var ticket = work.Observe(frame.Id);
        long revision;
        SoftProofSettings? proof;
        lock (proofGate) { revision = proofRevision; proof = PrintProof; }
        _ = work.Run(ticket, "developed", $"{maxDimension}:{revision}",
            () => ProduceDevelopedAsync(frame, maxDimension, ticket, revision, proof));
    }

    private async Task ProduceDevelopedAsync(LibraryFrameSnapshot frame, int maxDimension,
        ThumbnailWorkTracker.Ticket ticket, long revision, SoftProofSettings? proof)
    {
        if (!frame.CanDevelop || !work.Matches(ticket))
        {
            return;
        }

        await Develop.ForegroundRenderGate.WaitForIdleAsync().ConfigureAwait(false);
        await renderSlots.WaitAsync().ConfigureAwait(false);
        try
        {
            if (!work.Matches(ticket)) { return; }
            if (TryGetDeveloped(frame, proof, out DevelopedPreview existing) &&
                !PrintPreviewResolution.NeedsUpgrade(
                    (int)PrintPreviewResolution.PixelDimension(existing.Width, existing.Height),
                    maxDimension))
            {
                return;
            }

            string unusedDestination = Path.ChangeExtension(frame.SourcePath, ".print-preview.png");
            if (DevelopRequestFactory.Create(frame, unusedDestination).Request is not { } request)
            {
                return;
            }

            uint edge = DevelopPreviewProxy.BufferEdge(maxDimension);
            byte[] pixels = LargeManagedBuffers.Allocate((long)edge * edge * 4);
            DevelopedPreviewCacheIdentity? identity =
                DevelopedPreviewCacheIdentityFactory.TryCreate(frame, out var created)
                    ? created
                    : null;
            // 인화 미리보기의 프루프를 그대로 실어 보냅니다. 색영역 경고 판정도 여기서
            // ICM 이 합니다 — 화소를 손으로 흉내 내지 않습니다.
            PreviewTrace.Write(
                $"req.print {frame.Id} auto={request.AutoLevels}/{request.AutoNeutralBalance} " +
                $"target={request.DevelopTarget} exposure={request.ExposureStops} " +
                $"contrast={request.Contrast} look={request.FilmEmulation} edge={edge} " +
                $"proof={(PrintProof is { IsEnabled: true } ? PrintProof.Simulation.ToString() : "off")}");
            DevelopExportResult result = exporter.Preview(
                request, edge, edge, pixels, null, proof);
            if (!result.Succeeded || result.Cancelled || result.ImageWidth == 0U || result.ImageHeight == 0U ||
                result.ImageWidth > edge || result.ImageHeight > edge)
            {
                return;
            }
            if (PreviewTrace.IsEnabled)
            {
                PreviewTrace.Write(
                    $"made.print {frame.Id} {result.ImageWidth}x{result.ImageHeight} " +
                    Negaflow.Shell.Develop.PreviewPixelStats.Describe(
                        pixels, (int)result.ImageWidth, (int)result.ImageHeight));
            }

            if (ticket.Identity != ThumbnailCacheIdentity.Create(frame)) { return; }
            int count = checked((int)(result.ImageWidth * result.ImageHeight * 4));
            var preview = new DevelopedPreview(CopyPixels(pixels.AsSpan(0, count)),
                (int)result.ImageWidth, (int)result.ImageHeight, false) { Proof = proof };
            LargeManagedBuffers.Retire(pixels.LongLength);
            bool stored = false;
            work.Publish(ticket, () =>
            {
                lock (proofGate)
                {
                    if (revision != proofRevision) { return; }
                    if (developed.TryGetValue(frame.Id, out var newer) && newer.RecipeIdentity == ticket.Identity &&
                        Same(newer.Proof, proof) && (newer.Settled || newer.Width >= preview.Width && newer.Height >= preview.Height)) { return; }
                    RememberResident(frame.Id, preview, identity);
                    stored = true;
                }
            });
            if (stored) { RaiseReady(ticket); }
        }
        catch (Exception error) when (error is not OperationCanceledException)
        {
            _ = error;
        }
        finally
        {
            renderSlots.Release();
        }
    }

}
