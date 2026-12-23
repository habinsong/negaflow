using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace Negaflow.Shell.Views.Controls;

/// <summary>
/// 줄의 라벨을 그 줄의 컨트롤에 이어 줍니다. 이어 두지 않으면 내레이터가 값만 읽습니다.
/// </summary>
/// <remarks>단추는 자기 글자가 이름이므로 잇지 않습니다.</remarks>
internal static class ControlLabel
{
    public static void Attach(object? content, TextBlock label)
    {
        if (content is ComboBox or TextBox or NumberBox or Slider or ToggleSwitch or NegaflowPopupPicker &&
            content is FrameworkElement control &&
            AutomationProperties.GetLabeledBy(control) is null)
        {
            AutomationProperties.SetLabeledBy(control, label);
        }
    }
}
