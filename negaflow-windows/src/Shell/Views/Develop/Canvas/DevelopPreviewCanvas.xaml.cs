using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Negaflow.Interop;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Localization;

namespace Negaflow.Shell.Views.Develop.Canvas;

/// <summary>
/// 현상 미리보기 캔버스입니다. 사진·크롭 오버레이·픽셀 샘플러·결함 덮개를 그립니다.
/// GrainMend 도구 판정은 뷰가 콜백으로 먼저 받습니다.
/// </summary>
public sealed partial class DevelopPreviewCanvas : UserControl
{
    private CropWorkspaceState? crop;
    private CanvasViewportState? viewport;

    /// <summary>눌러 끌어 사진을 옮기는 도구입니다. macOS 캔버스의 `DragGesture` 자리입니다.</summary>
    private DevelopCanvasPanInteraction pan = null!;
    private CanvasCompareState? compare;
    private WriteableBitmap? previewBitmap;
    private WriteableBitmap? compareBeforeBitmap;
    private bool draggingCompareDivider;
    private readonly CanvasHudInteractionState hudInteraction = new();
    private CanvasHudKind? hudPressKind;
    private double hudPressX;
    private double hudPressY;
    private double hudPressOriginX;
    private double hudPressOriginY;
    private bool hudDragging;

    /// <summary>직전 치수의 비트맵입니다. 인터랙티브↔정착이 번갈아 올 때 다시 씁니다.</summary>
    private WriteableBitmap? spareBitmap;

    // 화면 색관리(`DisplayColorManagement`)로 옮긴 화소를 담는 버퍼입니다. 옮긴 값은 화면에만
    // 쓰고, 스포이드·비교·원근이 읽는 `PreviewPixels` 는 sRGB 그대로입니다.
    private byte[]? displayScratch;

    /// <summary>
    /// 화면 색 표가 바뀌었으니(창이 다른 모니터로 갔거나 프로파일이 바뀜) 지금 그림을 다시
    /// 그려 달라는 요청입니다. 캔버스가 받은 화소는 미리보기 코디네이터의 <b>임대 버퍼</b>라,
    /// 보관해 두었다 다시 그리면 다음 렌더가 덮어쓰는 중인 버퍼를 읽을 수 있습니다 — 그래서
    /// 직접 다시 그리지 않고 호스트가 새로 렌더하게 합니다.
    /// </summary>
    public event EventHandler? DisplayColorRedrawRequested;
    private readonly DevelopCanvasSampler sampler;
    private readonly DevelopCropOverlayPresenter cropOverlay;
    private readonly DevelopCanvasGuidedOverlay guided;
    private readonly DevelopCanvasDefectOverlay defects;
    private readonly DevelopCanvasCropInteraction cropInteraction;

    public DevelopPreviewCanvas()
    {
        using (Negaflow.Shell.Diagnostics.StartupTrace.Measure("  DevelopPreviewCanvas"))
        {
            InitializeComponent();
        }
        // HUD 끌기는 안쪽 단추가 눌림을 먼저 먹어도 받아야 합니다 — `HookHud` 주석 참고.
        HookHud(CompareHud, CanvasHudKind.Compare);
        HookHud(ZoomHud, CanvasHudKind.Zoom);
        sampler = new DevelopCanvasSampler(this);
        cropOverlay = new DevelopCropOverlayPresenter(this);
        guided = new DevelopCanvasGuidedOverlay(this);
        defects = new DevelopCanvasDefectOverlay(this);
        cropInteraction = new DevelopCanvasCropInteraction(this);
        // 창이 다른 모니터로 가거나 프로파일이 바뀌면 지금 그림을 새 표로 다시 그립니다.
        Loaded += (_, _) => Negaflow.Shell.Services.DisplayColorManagement.Changed += OnDisplayColorChanged;
        Unloaded += (_, _) => Negaflow.Shell.Services.DisplayColorManagement.Changed -= OnDisplayColorChanged;
        pan = new DevelopCanvasPanInteraction(
            CanvasHost,
            () => viewport,
            () => previewBitmap is null
                ? null
                : ((double)previewBitmap.PixelWidth, (double)previewBitmap.PixelHeight),
            ApplyImageFrame,
            shape => ProtectedCursor = shape is { } value
                ? Microsoft.UI.Input.InputSystemCursor.Create(value)
                : null);
    }

    /// <summary>적용 단추입니다. 카탈로그 쓰기는 뷰가 맡습니다.</summary>
    /// <summary>
    /// 설정 · 인터페이스의 "캔버스 배경" 입니다. 바탕색과 <b>캔버스 위 컨트롤의 글자색</b>이
    /// 함께 바뀝니다 — 흰 바탕에 흰 글자가 얹히면 컨트롤이 통째로 사라집니다(macOS 주석).
    /// </summary>
    public void ApplyCanvasBackground(CanvasBackgroundKind background)
    {
        if (canvasBackground == background && CanvasHost.Background is not null)
        {
            return;
        }
        canvasBackground = background;
        byte level = CanvasBackgroundColors.Byte(background);
        // 안쪽 Grid 에 칠합니다. UserControl 의 Background 는 기본 서식에 그것을 그리는
        // 요소가 없어 화면에 나오지 않고, Background 가 없는 Grid 는 히트 테스트도 되지
        // 않아 오른쪽 클릭이 아무 데도 닿지 않습니다 - 배경색과 우클릭 메뉴가 함께 죽어
        // 있던 이유가 이 하나입니다.
        CanvasHost.Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(
            Microsoft.UI.ColorHelper.FromArgb(255, level, level, level));
        CanvasHudChrome chrome = CanvasHudChrome.For(background);
        ZoomHud.ApplyChrome(chrome);
        CompareHud.ApplyChrome(chrome);
        Negaflow.Shell.Diagnostics.SettingsChangeLog.Write(
            $"canvas paint: {background} level={level} host={CanvasHost.Background is not null}");
    }

    private CanvasBackgroundKind canvasBackground = CanvasBackgroundKind.Black;

    /// <summary>
    /// 오른쪽 클릭 메뉴가 고른 배경색을 저장하는 자리입니다. macOS 는 캔버스를 오른쪽
    /// 클릭하면 "배경색" 메뉴가 뜨고, 고른 값이 설정과 같은 곳에 저장됩니다.
    /// </summary>
    public Action<CanvasBackgroundKind>? CanvasBackgroundPicked
    {
        get => canvasBackgroundPicked;
        set
        {
            canvasBackgroundPicked = value;
            // 메뉴도 안쪽 Grid 에 답니다. UserControl 에 달면 히트 테스트가 닿지 않습니다.
            CanvasHost.ContextFlyout = value is null
                ? null
                : Controls.CanvasBackgroundFlyout.Create(
                    () => canvasBackground,
                    kind => canvasBackgroundPicked?.Invoke(kind));
        }
    }

    private Action<CanvasBackgroundKind>? canvasBackgroundPicked;

    public event EventHandler? CropApplyRequested;

    /// <summary>취소 단추와 Esc 입니다. 세션 종료는 뷰가 맡습니다.</summary>
    public event EventHandler? CropCancelRequested;

    /// <summary>전체 프레임 단추입니다. 세션 갱신은 뷰가 맡습니다.</summary>
    public event EventHandler? CropFullRequested;

    /// <summary>호스트 크기가 바뀌면 올립니다. 가이드 선택 사각형을 다시 놓습니다.</summary>
    public event EventHandler<SizeChangedEventArgs>? HostSizeChanged;

    /// <summary>GrainMend 가 포인터를 먼저 받을 때 씁니다. true 면 크롭은 건너뜁니다.</summary>
    public Func<PointerRoutedEventArgs, bool>? TryHandlePointerPressed { get; set; }

    public Func<PointerRoutedEventArgs, bool>? TryHandlePointerMoved { get; set; }

    public Func<PointerRoutedEventArgs, bool>? TryHandlePointerReleased { get; set; }

    public Action<PointerRoutedEventArgs>? HandlePointerCancelled { get; set; }

    public Func<KeyRoutedEventArgs, bool>? TryHandleKeyDown { get; set; }

    public WriteableBitmap? PreviewBitmap => previewBitmap;

    /// <summary>
    /// 화면에 그린 미리보기 화소(BGRA8)입니다. macOS <c>CanvasView</c> 가 복제 도장에
    /// <c>referenceImage: image</c> 로 넘기는 것과 같은 것입니다.
    /// </summary>
    public byte[]? PreviewPixels => sampler.PreviewPixels;

    /// <summary>
    /// <see cref="PreviewPixels"/> 를 그린 변형입니다. 화면 그림에서 찾은 선을 원본 좌표로 되돌릴 때
    /// 지금 사진의 변형이 아니라 이것을 씁니다 — 슬라이더가 막 바뀌어 새 그림이 아직 오지 않았을
    /// 때 둘이 다릅니다. 모르면 null 입니다.
    /// </summary>
    public Negaflow.Catalog.ImageTransformRecipe? PreviewTransform { get; private set; }

    public bool HasPreview => PreviewImage.Visibility == Visibility.Visible;

    public bool HasCompareBefore => compareBeforeBitmap is not null;

    public void Attach(CropWorkspaceState cropState)
    {
        ArgumentNullException.ThrowIfNull(cropState);
        crop = cropState;
    }

    /// <summary>macOS <c>CanvasView.viewport</c> + <c>movableZoomHUD</c>.</summary>
    public void AttachViewport(CanvasViewportState viewportState)
    {
        ArgumentNullException.ThrowIfNull(viewportState);
        viewport = viewportState;
        ZoomHud.Bind(
            viewportState,
            () => (CanvasHost.ActualWidth, CanvasHost.ActualHeight),
            () => previewBitmap is null
                ? null
                : (previewBitmap.PixelWidth, previewBitmap.PixelHeight),
            ApplyImageFrame);
    }

    /// <summary>macOS <c>beforeAfterToggle</c> + <c>compareLabels</c>.</summary>
    public void AttachCompare(
        CanvasCompareState state,
        Action<CanvasCompareMode> onSelectMode,
        Action<string> onSelectBefore)
    {
        ArgumentNullException.ThrowIfNull(state);
        ArgumentNullException.ThrowIfNull(onSelectMode);
        ArgumentNullException.ThrowIfNull(onSelectBefore);
        compare = state;
        CompareHud.Bind(state, onSelectMode);
        CompareLabels.Bind(state, onSelectBefore, () => onSelectMode(CanvasCompareMode.Developed));
    }

    public void SetCompareFrameOptions(Func<IReadOnlyList<CanvasCompareBeforeOption>> source) =>
        CompareLabels.SetFrameOptions(source);

    public void BindSampler(
        Func<bool> isEnabled,
        Func<string?> selectedSourcePath,
        Func<bool> displayedIsProof)
    {
        sampler.Bind(isEnabled, selectedSourcePath, displayedIsProof);
    }

    public void KeepPreviewPixels(
        byte[]? pixels,
        uint width,
        uint height,
        Negaflow.Catalog.ImageTransformRecipe? transform = null)
    {
        sampler.KeepPreviewPixels(pixels, width, height);
        PreviewTransform = pixels is null ? null : transform;
    }

    public void FocusHost() => _ = CanvasHost.Focus(FocusState.Programmatic);

    public void CaptureHost(Microsoft.UI.Xaml.Input.Pointer pointer) =>
        CanvasHost.CapturePointer(pointer);

    public void ReleaseHost(Microsoft.UI.Xaml.Input.Pointer pointer) =>
        CanvasHost.ReleasePointerCapture(pointer);

    /// <summary>
    /// 크롭용 좌표 옮기기입니다. <paramref name="margin"/> 만큼 그림 밖도 받아 가장자리로
    /// 붙이고, 원래 자리가 그림 안이었는지와 프레임 크기를 함께 돌려줍니다.
    /// </summary>
    public bool TryMapPointerForCrop(
        PointerRoutedEventArgs args,
        double margin,
        out CropDisplayPoint point,
        out bool inside,
        out double frameWidth,
        out double frameHeight)
    {
        point = default;
        inside = false;
        frameWidth = 0.0;
        frameHeight = 0.0;
        Windows.Foundation.Point position = args.GetCurrentPoint(CanvasHost).Position;
        PreviewFrame frame;
        if (crop is { IsActive: true, OverlayFrame: { } overlayFrame })
        {
            frame = overlayFrame;
        }
        else if (!TryGetPreviewFrame(out frame))
        {
            return false;
        }
        frameWidth = frame.Width;
        frameHeight = frame.Height;
        bool mapped = frame.TryMapPoint(position.X, position.Y, margin, out point, out inside);
        if (Negaflow.Shell.PreviewTrace.IsEnabled)
        {
            string at = System.FormattableString.Invariant($"({position.X:F1},{position.Y:F1})");
            string box = System.FormattableString.Invariant(
                $"({frame.Left:F1},{frame.Top:F1},{frame.Width:F1},{frame.Height:F1})");
            string unit = System.FormattableString.Invariant($"({point.X:F4},{point.Y:F4})");
            Negaflow.Shell.PreviewTrace.Write(
                "crop.map pointer=" + at + " frame=" + box +
                " mapped=" + mapped + " inside=" + inside + " unit=" + unit);
        }
        return mapped;
    }

    public bool TryMapPointer(PointerRoutedEventArgs args, out CropDisplayPoint point)
    {
        Windows.Foundation.Point position = args.GetCurrentPoint(CanvasHost).Position;
        if (!TryGetPreviewFrame(out PreviewFrame frame))
        {
            point = default;
            Negaflow.Shell.PreviewTrace.Write("crop.map noframe");
            return false;
        }
        return frame.TryMapPoint(position.X, position.Y, out point);
    }

    public bool TryGetPreviewFrame(out PreviewFrame frame)
    {
        if (previewBitmap is null)
        {
            frame = default;
            return false;
        }
        if (viewport is not null)
        {
            return PreviewFrame.TryFromViewport(
                CanvasHost.ActualWidth,
                CanvasHost.ActualHeight,
                previewBitmap.PixelWidth,
                previewBitmap.PixelHeight,
                viewport.Scale,
                viewport.OffsetX,
                viewport.OffsetY,
                out frame);
        }

        return PreviewFrame.TryFrom(
            CanvasHost.ActualWidth,
            CanvasHost.ActualHeight,
            previewBitmap.PixelWidth,
            previewBitmap.PixelHeight,
            out frame);
    }

    public void ShowEmpty()
    {
        PreviewImage.Visibility = Visibility.Collapsed;
        HideCompareBefore();
        CompareHud.Visibility = Visibility.Collapsed;
        EmptyCanvasPanel.Visibility = Visibility.Visible;
    }

    public void Present(byte[] pixels, int width, int height)
    {
        // 크기가 바뀔 때만 새로 만듭니다. 슬라이더를 끄는 동안 매 프레임 할당하지 않기 위해서입니다.
        //
        // 두 벌을 들고 있는 이유: 한 번의 편집이 **인터랙티브 패스와 정착 패스** 두 그림을
        // 보내고 둘의 치수가 다릅니다(예 2304 상자 → 2304×1540, 정착 3600 → 3600×2406).
        // 한 벌만 들면 두 패스가 서로를 밀어내 **슬라이더 한 칸마다 두 번** 새 비트맵을
        // 할당했습니다 — 정착본 하나가 34.6MB 라 UI 스레드에 그대로 얹혔습니다.
        if (previewBitmap is null ||
            previewBitmap.PixelWidth != width ||
            previewBitmap.PixelHeight != height)
        {
            if (spareBitmap is { } spare &&
                spare.PixelWidth == width &&
                spare.PixelHeight == height)
            {
                spareBitmap = previewBitmap;
                previewBitmap = spare;
            }
            else
            {
                spareBitmap = previewBitmap;
                LargeManagedBuffers.MakeRoom((long)width * height * 4);
                previewBitmap = new WriteableBitmap(width, height);
            }
            PreviewImage.Source = previewBitmap;
        }

        int written = width * height * 4;
        byte[] shown = Negaflow.Shell.Services.DisplayColorManagement.ForDisplay(
            pixels, width, height, ref displayScratch);
        using (Stream buffer = previewBitmap.PixelBuffer.AsStream())
        {
            // 원근 보정의 빈 곳은 알파에 커버리지 0 이 실려 옵니다 — 화면에는 불투명 흰색으로 씁니다.
            PreviewCoverage.WriteOpaque(buffer, shown, written);
        }
        previewBitmap.Invalidate();
        // 자리표시자(사진을 막 바꿨을 때의 썸네일)가 걸려 있으면 여기서 되돌립니다.
        // `Present` 는 크기가 같으면 비트맵을 다시 만들지 않으므로 Source 를 확인해야 합니다.
        if (!ReferenceEquals(PreviewImage.Source, previewBitmap))
        {
            PreviewImage.Source = previewBitmap;
        }
        PreviewImage.Visibility = Visibility.Visible;
        EmptyCanvasPanel.Visibility = Visibility.Collapsed;
        ApplyImageFrame();
        ZoomHud.RefreshZoomText();
        CompareHud.Visibility = Visibility.Visible;
        CompareHud.Refresh();
        ApplyHudLayout();
    }

    /// <summary>macOS unedited / raw <c>beforeImage</c>.</summary>
    public void PresentCompareBefore(byte[] pixels, int width, int height)
    {
        if (compareBeforeBitmap is null ||
            compareBeforeBitmap.PixelWidth != width ||
            compareBeforeBitmap.PixelHeight != height)
        {
            LargeManagedBuffers.MakeRoom((long)width * height * 4);
            compareBeforeBitmap = new WriteableBitmap(width, height);
            CompareBeforeImage.Source = compareBeforeBitmap;
        }

        int written = width * height * 4;
        byte[] shown = Negaflow.Shell.Services.DisplayColorManagement.ForDisplay(
            pixels, width, height, ref displayScratch);
        using (Stream buffer = compareBeforeBitmap.PixelBuffer.AsStream())
        {
            PreviewCoverage.WriteOpaque(buffer, shown, written);
        }

        compareBeforeBitmap.Invalidate();
        if (compare is not null)
        {
            compare.CanCompare = true;
        }

        ApplyImageFrame();
        CompareHud.Refresh();
    }

    private void OnDisplayColorChanged(object? sender, EventArgs e)
    {
        _ = sender;
        _ = e;
        if (previewBitmap is not null && PreviewImage.Visibility == Visibility.Visible)
        {
            DisplayColorRedrawRequested?.Invoke(this, EventArgs.Empty);
        }
    }

    public void HideCompareBefore()
    {
        compareBeforeBitmap = null;
        CompareBeforeImage.Source = null;
        CompareBeforeImage.Visibility = Visibility.Collapsed;
        CompareDividerLayer.Visibility = Visibility.Collapsed;
        if (compare is not null)
        {
            compare.CanCompare = false;
        }

        CompareHud.Refresh();
    }

    public void RefreshCompare()
    {
        ApplyImageFrame();
        CompareHud.Refresh();
    }

    /// <summary>평판 오버레이에 캔버스가 지금 그리는 사진 자리를 넘깁니다.</summary>
    internal void RefreshFlatbedOverlayFrame()
    {
        if (TryGetPreviewFrame(out PreviewFrame frame))
        {
            FlatbedOverlay.SetExternalImageFrame(
                frame.Left, frame.Top, frame.Width, frame.Height);
        }
    }

    public void RenderCropOverlay(bool refreshFrame = false)
    {
        if (crop is null)
        {
            cropOverlay.Hide();
            return;
        }

        PreviewFrame frame;
        if (refreshFrame || crop.OverlayFrame is not { } overlayFrame)
        {
            if (!TryGetPreviewFrame(out frame))
            {
                cropOverlay.Hide();
                return;
            }
            crop.SetOverlayFrame(frame);
        }
        else
        {
            frame = overlayFrame;
        }
        cropOverlay.Render(crop, frame);
    }

    public void HideCropOverlay() => cropOverlay.Hide();

    public void ShowGuidedSelection(CropDisplayPoint start, CropDisplayPoint current)
    {
        if (!TryGetPreviewFrame(out PreviewFrame frame))
        {
            guided.Hide();
            return;
        }
        guided.Render(start, current, frame);
    }

    public void HideGuidedSelection() => guided.Hide();

    public void ShowDefectPixels(byte[] bgra, int width, int height) =>
        defects.Show(bgra, width, height);

    public void HideDefectOverlay() => defects.Hide();

    /// <summary>
    /// macOS <c>basePickerOverlay</c> — 스포이드 모드일 때만 안내 캡슐이 뜹니다.
    /// </summary>
    public void ShowBasePickerPrompt(bool visible)
    {
        BasePickerPromptText.Text = AppResources.Get("developBasePickerPrompt", "Text");
        BasePickerPrompt.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>
    /// macOS 중립 스포이드 안내 — 베이스 스포이드와 같은 캡슐에 문구만 바꿔 띄웁니다(두 스포이드는
    /// 동시에 켜지지 않습니다).
    /// </summary>
    public void ShowNeutralPickerPrompt(bool visible)
    {
        BasePickerPromptText.Text = AppResources.Get(
            visible ? "developNeutralPickerPrompt" : "developBasePickerPrompt", "Text");
        BasePickerPrompt.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>다각형 완료를 눌렀을 때입니다.</summary>
    public event EventHandler? LocalAdjustmentFinishPolygonRequested;

    /// <summary>안내 캡슐의 를 눌렀을 때입니다. macOS 는 그리기를 끕니다.</summary>
    public event EventHandler? LocalAdjustmentCloseRequested;

    /// <summary>
    /// macOS `promptBar` — 그리는 동안만 뜨고, 다각형 꼭짓점이 셋 이상이면 완료 단추가 섭니다.
    /// </summary>
    public void ShowLocalAdjustmentPrompt(bool visible, string glyph, bool canFinishPolygon)
    {
        LocalAdjustmentPrompt.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
        LocalAdjustmentPromptIcon.Glyph = glyph;
        LocalAdjustmentFinishPolygonButton.Visibility = visible && canFinishPolygon
            ? Visibility.Visible
            : Visibility.Collapsed;
    }

    private void OnLocalAdjustmentFinishPolygonClicked(object sender, RoutedEventArgs args)
    {
        _ = sender;
        _ = args;
        LocalAdjustmentFinishPolygonRequested?.Invoke(this, EventArgs.Empty);
    }

    private void OnLocalAdjustmentCloseClicked(object sender, RoutedEventArgs args)
    {
        _ = sender;
        _ = args;
        LocalAdjustmentCloseRequested?.Invoke(this, EventArgs.Empty);
    }

    public void Localize()
    {
        EmptyCanvasTitleLocalized.Text = AppResources.Get("emptyCanvasTitle", "Text");
        EmptyCanvasDescriptionLocalized.Text =
            AppResources.Get("emptyCanvasDescription", "Text");
        BasePickerPromptText.Text = AppResources.Get("developBasePickerPrompt", "Text");
        LocalAdjustmentPromptText.Text = AppResources.Get("developLocalDrawPrompt", "Text");
        SetButtonText(
            LocalAdjustmentFinishPolygonButton,
            AppResources.Get("developLocalFinishPolygon", "Text"));
        ZoomHud.Localize();
        CompareHud.Localize();
        CompareLabels.Localize();
        SetButtonText(CropApplyButton, AppResources.Get("developCropApply", "Text"));
        SetButtonText(CropFullButton, AppResources.Get("developCropFull", "Text"));
        SetButtonText(CropCancelButton, AppResources.Get("developCropCancel", "Text"));
        AutomationProperties.SetName(CropSelection, AppResources.Get("developCropArea", "Text"));
    }

    internal void RaiseCropApply() => CropApplyRequested?.Invoke(this, EventArgs.Empty);

    internal void RaiseCropCancel() => CropCancelRequested?.Invoke(this, EventArgs.Empty);

    internal void RaiseCropFull() => CropFullRequested?.Invoke(this, EventArgs.Empty);

    private void OnCanvasSizeChanged(object sender, SizeChangedEventArgs args)
    {
        // 확대한 사진이 패널 위로 넘치지 않게 캔버스를 잘라 둡니다.
        CanvasHost.Clip = new Microsoft.UI.Xaml.Media.RectangleGeometry
        {
            Rect = new Windows.Foundation.Rect(
                0, 0, Math.Max(0, args.NewSize.Width), Math.Max(0, args.NewSize.Height)),
        };
        _ = sender;
        ApplyImageFrame();
        ApplyHudLayout();
        RenderCropOverlay(refreshFrame: true);
        HostSizeChanged?.Invoke(this, args);
    }

    private void ApplyImageFrame()
    {
        if (!TryGetPreviewFrame(out PreviewFrame frame))
        {
            return;
        }

        PositionSurface(PreviewImage, frame);
        PositionSurface(DefectOverlayImage, frame);
        ApplyCompareLayout(frame);
        ApplyHudLayout();
        // 평판 프레임 사각형도 같은 자리에 얹힙니다. macOS 는 `imageLayer` 와
        // `FlatbedScanAreaOverlay` 에 같은 `imageFrame` 을 넘깁니다.
        if (FlatbedOverlay.Visibility == Visibility.Visible)
        {
            FlatbedOverlay.SetExternalImageFrame(
                frame.Left, frame.Top, frame.Width, frame.Height);
        }
        // 크롭도 **같은 프레임**을 써야 합니다. macOS 는 `canvasFittedImageFrame(..., scale:
        // viewport.scale, offset: viewport.offset)` 하나를 `imageLayer` 와 `CropOverlay` 에
        // 똑같이 넘깁니다(`CanvasView.swift`). Windows 는 여기서 사진만 다시 놓고 크롭은
        // 옛 프레임에 남겨 둬서, 확대하면 크롭이 사진 안쪽으로 들어가고 축소하면 사진보다
        // 넓게 잡혔습니다.
        RenderCropOverlay(refreshFrame: true);
        ImageFrameChanged?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>사진이 그려진 자리가 바뀌었습니다(새 미리보기·확대·이동). 변환 안내선이 따라 그립니다.</summary>
    public event EventHandler? ImageFrameChanged;

    private void OnCropApplyClicked(object sender, RoutedEventArgs args)
    {
        _ = sender;
        _ = args;
        RaiseCropApply();
    }

    private void OnCropFullClicked(object sender, RoutedEventArgs args)
    {
        _ = sender;
        _ = args;
        RaiseCropFull();
    }

    private void OnCropCancelClicked(object sender, RoutedEventArgs args)
    {
        _ = sender;
        _ = args;
        RaiseCropCancel();
    }

    private static void SetButtonText(Button button, string text)
    {
        button.Content = text;
        AutomationProperties.SetName(button, text);
        ToolTipService.SetToolTip(button, text);
    }
}
