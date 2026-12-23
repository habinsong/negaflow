using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Localization;
using Negaflow.Shell.Views.Controls;

namespace Negaflow.Shell.Views.Develop.Presets;

/// <summary>
/// 보고 있는 사진과 고른 다른 사진을 같은 양만큼 함께 옮깁니다. 값을 똑같이 맞추는 붙여넣기 바로
/// 아래에 둡니다. 슬라이더는 기본 톤·색상 구역의 것과 같은 범위와 눈금입니다.
/// </summary>
public sealed partial class DevelopRelativeAdjustSection : UserControl
{
    private readonly (RelativeAdjustmentKind Kind, InspectorSlider Slider)[] sliders;
    private DevelopPanelState? panel;

    public DevelopRelativeAdjustSection()
    {
        InitializeComponent();
        WarmthControl.PositionExponent = ColorModelRecipe.WhiteBalancePositionExponent;
        TintControl.PositionExponent = ColorModelRecipe.WhiteBalancePositionExponent;
        sliders =
        [
            (RelativeAdjustmentKind.Exposure, ExposureControl),
            (RelativeAdjustmentKind.Density, DensityControl),
            (RelativeAdjustmentKind.Warmth, WarmthControl),
            (RelativeAdjustmentKind.Tint, TintControl),
        ];
        foreach ((RelativeAdjustmentKind kind, InspectorSlider slider) in sliders)
        {
            slider.ValueChanged += (_, args) => Adjust(kind, args.Value);
        }
    }

    /// <summary>고른 사진들의 값이 바뀌었습니다. 인스펙터와 미리보기를 맞출 자리입니다.</summary>
    public event EventHandler? Adjusted;

    public void Bind(DevelopPanelState hostPanel)
    {
        ArgumentNullException.ThrowIfNull(hostPanel);
        panel = hostPanel;
    }

    public void Update()
    {
        int count = panel?.Tone.SelectionTargets.Count ?? 0;
        Visibility = count > 1 ? Visibility.Visible : Visibility.Collapsed;
        if (panel is null || count < 2)
        {
            return;
        }
        TitleText.Text = AppResources.Get("relativeAdjustTitle", "Text");
        CountText.Text = count.ToString(CultureInfo.CurrentCulture);
        foreach ((RelativeAdjustmentKind kind, InspectorSlider slider) in sliders)
        {
            double limit = panel.Tone.RelativeLimit(kind);
            slider.Minimum = -limit;
            slider.Maximum = limit;
            slider.Value = panel.Tone.RelativeValue(kind);
        }
        ExposureControl.Label = AppResources.Get("developExposure", "Text");
        DensityControl.Label = AppResources.Get("developDensity", "Text");
        WarmthControl.Label = AppResources.Get("developWarmth", "Text");
        TintControl.Label = AppResources.Get("developTint", "Text");
    }

    private void Adjust(RelativeAdjustmentKind kind, double value)
    {
        if (panel?.Tone.AdjustSelection(kind, value) == LibraryFrameError.None)
        {
            Adjusted?.Invoke(this, EventArgs.Empty);
        }
    }
}
