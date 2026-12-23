using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Localization;

namespace Negaflow.Shell.Views.Controls;

/// <summary>
/// 내보내기가 실패했을 때만 도구줄에 나옵니다. 누르면 무엇이 왜 나가지 못했는지 보이고, 실패한
/// 출력만 다시 낼 수 있습니다.
/// </summary>
/// <remarks>
/// 진행 고리 옆에 둡니다. 내보내기 단추 아래에 줄을 쌓으면 성공할 때마다 카드가 움직이고, 도구줄
/// 단추나 인화뷰에서 내보낸 결과는 그 자리에서 보이지 않습니다.
/// </remarks>
public sealed partial class ExportFailureIndicator : UserControl
{
    private ExportFailureReport? report;

    public ExportFailureIndicator() => InitializeComponent();

    public void Show(ExportFailureReport? failures)
    {
        report = failures;
        FailureFlyout.Hide();
        ItemList.Children.Clear();
        if (failures is null)
        {
            Visibility = Visibility.Collapsed;
            return;
        }
        foreach (ExportFailure failure in failures.Items)
        {
            StackPanel item = new() { Spacing = 2 };
            if (failure.Name.Length > 0)
            {
                item.Children.Add(new TextBlock
                {
                    Text = failure.Name,
                    FontSize = 12,
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    TextWrapping = TextWrapping.Wrap,
                });
            }
            item.Children.Add(new TextBlock
            {
                Text = failure.Reason,
                FontSize = 12,
                IsTextSelectionEnabled = true,
                TextWrapping = TextWrapping.Wrap,
            });
            ItemList.Children.Add(item);
        }
        RetryButton.Visibility = failures.Retry is null ? Visibility.Collapsed : Visibility.Visible;
        Localize();
        Visibility = Visibility.Visible;
        // 화면 낭독기는 값이 바뀐 것만으로는 읽지 않습니다. 알려 줘야 읽습니다.
        FrameworkElementAutomationPeer.CreatePeerForElement(TitleText)?
            .RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    public void Localize()
    {
        if (report is null)
        {
            return;
        }
        TitleText.Text = AppResources.FormatInteger("exportFailuresFormat", "Text", report.Items.Count);
        AutomationProperties.SetName(FailureButton, TitleText.Text);
        DismissButton.Content = AppResources.Get("closePanel", "Value");
        RetryButton.Content = AppResources.Get("exportRetryFailed", "Content");
    }

    private void OnDismissClick(object sender, RoutedEventArgs args) => Show(null);

    private async void OnRetryClick(object sender, RoutedEventArgs args)
    {
        FailureFlyout.Hide();
        if (report?.Retry is { } retry)
        {
            await retry();
        }
    }
}
