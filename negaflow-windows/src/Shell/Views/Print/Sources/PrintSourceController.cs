using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Negaflow.Catalog;
using Negaflow.Shell;
using Negaflow.Shell.Library;
using Negaflow.Shell.Localization;
using Negaflow.Shell.Print;
using Negaflow.Shell.Views.Library.Browser;
using Negaflow.Shell.Views;

namespace Negaflow.Shell.Views.Print.Sources;

/// <summary>
/// 인화 화면의 파일 트리·필름스트립·선택입니다. 미리보기 그리기와 다른 이유로 바뀝니다.
/// </summary>
internal sealed class PrintSourceController
{
    private readonly PrintSourceSurface surface;
    private readonly Action redraw;
    private int builtFrameCount;
    private IReadOnlyList<LibraryFrameListItem> filmstripItems = [];
    private LibraryHostService? libraryHost;
    private ThumbnailService? thumbnails;

    /// <summary>숨어 있는 동안 선택이나 썸네일이 바뀌었습니다. 다시 보일 때 한 번에 맞춥니다.</summary>
    private bool isStale;

    internal PrintSourceController(PrintSourceSurface surface, Action redraw)
    {
        this.surface = surface;
        this.redraw = redraw;
    }

    internal ThumbnailService? Thumbnails => thumbnails;

    /// <summary>
    /// 인화할 사진들입니다. 라이브러리에서 고른 것을 그대로 씁니다 — macOS 도 같은 선택을
    /// 봅니다.
    /// </summary>
    internal IReadOnlyList<LibraryFrameSnapshot> Sources =>
        PrintSourceSelection.Resolve(
            libraryHost?.SelectedFrames ?? [],
            libraryHost?.Frames ?? []);

    private IReadOnlyList<LibraryFrameSnapshot> EligibleFrames =>
        PrintSourceSelection.Eligible(libraryHost?.Frames ?? []);

    private string? ActiveSourceFrameId =>
        PrintSourceSelection.ActiveFrameId(libraryHost?.ActiveFrameId, Sources);

    /// <summary>
    /// 썸네일이 도착하면 판을 다시 그립니다. 인화 화면은 라이브러리와 같은 캐시를 봅니다 —
    /// 같은 사진을 두 번 만들 이유가 없습니다.
    /// </summary>
    internal void AttachThumbnails(ThumbnailService service)
    {
        ArgumentNullException.ThrowIfNull(service);
        if (thumbnails is not null)
        {
            thumbnails.ThumbnailReady -= OnThumbnailReady;
        }
        thumbnails = service;
        thumbnails.ThumbnailReady += OnThumbnailReady;
    }

    internal void ShowLibrary(LibraryHostService host)
    {
        ArgumentNullException.ThrowIfNull(host);
        if (libraryHost is { } previous)
        {
            previous.SelectionChanged -= OnSelectionChanged;
        }
        libraryHost = host;
        host.SelectionChanged += OnSelectionChanged;
        isStale = false;
        // 고른 사진의 썸네일이 아직 없을 수 있습니다. 미리보기가 그림 없이 시작하지 않도록
        // 여기서 한 번 청합니다.
        foreach (LibraryFrameSnapshot frame in Sources)
        {
            thumbnails?.Request(frame);
        }
        RebuildFilesTree();
        SynchronizeFilmstrip();
        SynchronizeSidebar();
        redraw();
    }

    /// <summary>
    /// 좌측 "파일" 탭에서 사진을 눌렀습니다. Shift · Ctrl 은 필름스트립과 같은 규칙으로
    /// 풀립니다 — macOS <c>selectFrame(_:orderedFrameIDs:modifiers:)</c> 하나가 세 자리를
    /// 모두 답니다.
    /// </summary>
    internal void HandleTreeInvoked(object? sender, Negaflow.Shell.Views.Library.Sources.LibraryFrameInvocation invocation)
    {
        _ = sender;
        ArgumentNullException.ThrowIfNull(invocation);
        libraryHost?.SelectFrame(
            invocation.FrameId,
            invocation.OrderedFrameIds,
            invocation.Modifiers);
    }

    /// <summary>
    /// 필름스트립에서 사진을 눌렀습니다. Shift · Ctrl 을 함께 눌렀으면 여러 장이 남고, 그
    /// 여러 장이 그대로 인화할 사진이 됩니다 — macOS 도 같은 선택 하나를 봅니다.
    /// </summary>
    internal void HandleFilmstripSelected(object? sender, LibraryFrameListItem item)
    {
        _ = sender;
        libraryHost?.SelectFrame(
            item.Id,
            [.. filmstripItems.Select(candidate => candidate.Id)],
            LibraryModifierKeys.Current());
    }

    /// <summary>
    /// 썸네일이나 현상본이 새로 왔습니다. 판이 들고 있던 풀어 둔 그림을 버려야 새 그림이
    /// 보입니다 — 그때 말고는 버리지 않습니다(끌 때마다 다시 풀면 느려집니다).
    /// </summary>
    internal event EventHandler? PreviewImageArrived;

    /// <summary>사진마다 마지막으로 판을 다시 그린 때입니다.</summary>
    private readonly Dictionary<string, long> lastRedrawTicks = [];

    /// <summary>
    /// 같은 사진 때문에 판을 다시 그리는 최소 간격입니다.
    /// </summary>
    /// <remarks>
    /// 판을 그릴 때 현상본이 없으면 다시 현상을 청합니다. 그 현상이 끝나면 다시 이 알림이
    /// 오고, 그 알림이 또 판을 그립니다 — 실측 <b>초당 94회</b>가 돌아 UI 스레드가 화면을
    /// 합성하지 못하고 창이 검게 멈췄습니다. 같은 사진의 알림은 이 간격 안에서 한 번만
    /// 받아 고리를 끊습니다. 새 그림은 다음 알림에 반영되므로 잃는 것은 없습니다.
    /// </remarks>
    private const long RedrawIntervalTicks = TimeSpan.TicksPerMillisecond * 250;

    private void OnThumbnailReady(string frameId)
    {
        if (!surface.IsShown())
        {
            isStale = true;
            return;
        }
        long now = Environment.TickCount64 * TimeSpan.TicksPerMillisecond;
        if (lastRedrawTicks.TryGetValue(frameId, out long last) &&
            now - last < RedrawIntervalTicks)
        {
            return;
        }
        lastRedrawTicks[frameId] = now;
        Negaflow.Shell.PreviewTrace.Write("print.thumb " + frameId);
        PreviewImageArrived?.Invoke(this, EventArgs.Empty);
        if (thumbnails?.TryGet(frameId) is { } jpeg)
        {
            Microsoft.UI.Xaml.Media.ImageSource? decoded = LibraryWorkspaceView.DecodeThumbnail(jpeg);
            LibraryFrameListItem? item = filmstripItems.FirstOrDefault(candidate =>
                string.Equals(candidate.Id, frameId, StringComparison.Ordinal));
            if (item is not null)
            {
                item.Thumbnail = decoded;
            }
            // 스트립은 목록을 다시 지어도 **예전 항목 객체**를 붙들고 있습니다(현상뷰
            // `DevelopFrameList.OnThumbnailReady` 와 같은 이유). 새 객체만 갱신하면 다른 사진으로
            // 갔다 올 때까지 썸네일이 비어 있었습니다.
            surface.Filmstrip.ApplyThumbnail(frameId, decoded);
        }
        redraw();
    }

    private void OnSelectionChanged(object? sender, EventArgs args)
    {
        _ = sender;
        _ = args;
        // 현상·라이브러리에서 사진을 넘길 때마다 숨은 스트립·트리·판을 다시 세우면 그 값이
        // 그대로 화면 스레드 비용입니다(실측 한 장에 29~34ms).
        if (!surface.IsShown())
        {
            isStale = true;
            return;
        }
        SynchronizeSelection();
    }

    /// <summary>인화뷰가 다시 보일 때입니다. 숨은 동안 바뀐 선택과 썸네일을 한 번에 맞춥니다.</summary>
    /// <returns>맞춘 것이 있으면 <see langword="true"/> 이며, 판도 이미 다시 그렸습니다.</returns>
    internal bool SynchronizeIfStale()
    {
        if (!isStale || libraryHost is null)
        {
            return false;
        }
        isStale = false;
        PreviewImageArrived?.Invoke(this, EventArgs.Empty);
        SynchronizeSelection();
        return true;
    }

    private void SynchronizeSelection()
    {
        Negaflow.Shell.PreviewTrace.Write("print.selection");
        // 고른 사진이 바뀌면 파일 목록의 강조도 따라가야 합니다 — 목록을 통째로 다시 짓지
        // 않고 강조만 옮깁니다.
        surface.FilesTree.SetSelection(
            ActiveSourceFrameId, libraryHost?.SelectedFrameIds ?? []);
        SynchronizeFilmstrip();
        if (builtFrameCount != EligibleFrames.Count)
        {
            RebuildFilesTree();
        }
        SynchronizeSidebar();
        redraw();
    }

    /// <summary>
    /// macOS PrintWorkspaceSidebar의 Files 탭과 같은 폴더/사진 트리입니다. Library와 같은
    /// 투영을 사용해 인화 화면만 별도의 파일 목록을 갖지 않게 합니다.
    /// </summary>
    private void RebuildFilesTree()
    {
        builtFrameCount = 0;
        if (libraryHost is null)
        {
            Negaflow.Shell.PreviewTrace.Write("files.print.rebuild host=null");
            surface.FilesTree.SetSections([]);
            return;
        }
        IReadOnlyList<LibraryFrameSnapshot> eligibleFrames = EligibleFrames;
        LibraryBrowserProjection projection = LibraryBrowserProjector.Create(
            LibraryFrameListItems.From(
                eligibleFrames,
                libraryHost.SourceAvailabilityByFrameId),
            libraryHost.Folders,
            libraryHost.FolderAvailabilityById,
            LibraryBrowserViewMode.Folders,
            includeEmptyFolders: false);
        Negaflow.Shell.PreviewTrace.Write(
            $"files.print.rebuild host=ok frames={eligibleFrames.Count} " +
            $"folders={libraryHost.Folders.Count} sections={projection.FolderSections.Count}");
        // 고른 사진과 그 폴더가 파랗게 되도록 라이브러리 · 현상과 같은 값을 넣습니다.
        surface.FilesTree.SetSelection(
            ActiveSourceFrameId, libraryHost?.SelectedFrameIds ?? []);
        surface.FilesTree.SetSections(projection.FolderSections);
        builtFrameCount = projection.FolderSections.Sum(section => section.Items.Count);
    }

    /// <summary>
    /// 언어가 바뀌면 사이드바 머리글("사진 없음")과 필름스트립 항목 이름을 다시 만듭니다.
    /// 둘 다 만들 때 문구가 정해지므로 다시 만들지 않으면 옛 언어로 남습니다.
    /// </summary>
    internal void Localize()
    {
        RebuildFilesTree();
        SynchronizeFilmstrip();
        SynchronizeSidebar();
    }

    private void SynchronizeSidebar()
    {
        string? activeFrameId = ActiveSourceFrameId;
        LibraryFrameSnapshot? activeFrame = Sources.FirstOrDefault(frame =>
            string.Equals(frame.Id, activeFrameId, StringComparison.Ordinal));
        string title = activeFrame is null
            ? AppResources.Get("noFrame", "Text")
            : LibraryFrameNaming.DisplayName(activeFrame);
        surface.LeftHeader.Text = title;
        surface.RightHeader.Text = title;
        ToolTipService.SetToolTip(surface.LeftHeader, title);
        ToolTipService.SetToolTip(surface.RightHeader, title);

        surface.ApplySourcePane(EligibleFrames.Count > 0);
        surface.FilesTree.SetSelection(activeFrameId, libraryHost?.SelectedFrameIds ?? []);
    }

    private void SynchronizeFilmstrip()
    {
        if (libraryHost is null)
        {
            surface.Filmstrip.ShowFrames([], -1);
            filmstripItems = [];
            return;
        }
        // 하단바가 정한 범위와 차례를 씁니다 - 현상뷰와 같은 하나입니다.
        filmstripItems = [.. FilmstripPresentation
            .Project(libraryHost, surface.Presentation())
            .Where(item => !item.Frame.IsPreviewScan)];
        // **기준이 목록에 없으면 가장 최근 사진입니다 — 첫 장이 아닙니다.**
        // 앞 판은 `FirstOrDefault` 가 못 찾았을 때 튜플 기본값의 `index`(=0)를 그대로 써서,
        // 스캔·가져오기 직후처럼 기준이 잠깐 목록 밖에 있으면 맨 앞 사진으로 접혔습니다.
        // macOS `selectMostRecentAvailableFrameIfNeeded()` 와 같은 규칙을 씁니다 —
        // 현상뷰 필름스트립과 같은 하나입니다.
        int selectedIndex = -1;
        if (ActiveSourceFrameId is { } activeFrameId)
        {
            for (int index = 0; index < filmstripItems.Count; ++index)
            {
                if (string.Equals(filmstripItems[index].Id, activeFrameId, StringComparison.Ordinal))
                {
                    selectedIndex = index;
                    break;
                }
            }
        }
        if (selectedIndex < 0)
        {
            selectedIndex = FilmstripScopes.MostRecentIndex(filmstripItems);
        }
        _ = LibraryThumbnailBinder.Hydrate(thumbnails, filmstripItems, "print");
        surface.Filmstrip.ShowFrames(filmstripItems, selectedIndex);
        // 고른 사진이 여러 장이면 스트립도 여러 장을 밝게 냅니다.
        surface.Filmstrip.SynchronizeSelection(
            [.. libraryHost.SelectedFrames
                .Where(frame => !frame.IsPreviewScan)
                .Select(frame => frame.Id)],
            ActiveSourceFrameId);
    }
}
