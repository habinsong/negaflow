using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Negaflow.Shell.Agent;

namespace Negaflow.Shell.Views.Controls;

/// <summary>라이브러리·현상·인화의 왼쪽 레일 맨 아래에 놓는 N 단추. 플러그인이 설치돼 있을 때만 보입니다.</summary>
public sealed partial class AgentRailButton : UserControl
{
    private AgentController? controller;

    public AgentRailButton()
    {
        InitializeComponent();
        Letter.Text = "N";
    }

    internal void Attach(AgentController agent)
    {
        controller = agent;
        agent.PluginChanged += (_, _) => Update();
        Update();
    }

    private void Update()
    {
        Visibility = controller?.Plugin is null ? Visibility.Collapsed : Visibility.Visible;
        if (controller?.Plugin is { } plugin)
        {
            AutomationProperties.SetName(OpenButton, plugin.Manifest.Name);
            ToolTipService.SetToolTip(OpenButton, plugin.Manifest.Name);
        }
    }

    private async void OnClicked(object sender, RoutedEventArgs args)
    {
        if (controller is { } agent)
        {
            await agent.OpenWindowAsync();
        }
    }
}
