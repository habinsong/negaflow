using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Negaflow.Shell.Localization;

/// <summary>
/// WinUI 기본 글꼴은 앱을 켤 때의 언어로 정해집니다. 켠 뒤에 언어를 바꾸면 글꼴도 여기서 바꿉니다.
/// </summary>
internal static class LanguageFont
{
    private const string ResourceKey = "ContentControlThemeFontFamily";

    private static FontFamily? chosen;

    /// <summary>언어가 바뀐 뒤 창 하나에 새 글꼴을 겁니다.</summary>
    public static void Change(FrameworkElement root)
    {
        chosen = AppResources.DisplayLanguage[..2] switch
        {
            "ja" => new FontFamily("Yu Gothic UI"),
            "ko" => new FontFamily("Malgun Gothic"),
            "zh" => new FontFamily("Segoe UI, Microsoft YaHei UI"),
            _ => null,
        };
        if (chosen is null)
        {
            Application.Current.Resources.Remove(ResourceKey);
        }
        else
        {
            Application.Current.Resources[ResourceKey] = chosen;
        }
        Apply(root);
        // 이미 그린 컨트롤은 테마가 바뀔 때만 자원을 다시 읽습니다.
        ElementTheme theme = root.RequestedTheme;
        root.RequestedTheme = root.ActualTheme == ElementTheme.Dark ? ElementTheme.Light : ElementTheme.Dark;
        root.RequestedTheme = theme;
    }

    /// <summary>글자는 글꼴을 가장 가까운 컨트롤에서 물려받습니다.</summary>
    public static void Apply(DependencyObject element)
    {
        if (element is Control control)
        {
            if (chosen is null)
            {
                control.ClearValue(Control.FontFamilyProperty);
            }
            else
            {
                control.FontFamily = chosen;
            }
            return;
        }
        for (int index = 0; index < VisualTreeHelper.GetChildrenCount(element); ++index)
        {
            Apply(VisualTreeHelper.GetChild(element, index));
        }
    }
}
