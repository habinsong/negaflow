using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Negaflow.Shell.Localization;
using Negaflow.Shell.Views.Controls;

namespace Negaflow.Shell.Views;

/// <summary>
/// 스캐너 플러그인 승인과 승인 취소입니다. macOS <c>ScannerPluginTrustRows</c> 의 마지막 행 자리입니다.
/// </summary>
public sealed partial class SettingsRootView
{
    private readonly List<Button> pluginApprovalButtons = [];
    private ScanSessionController? observedScannerSession;
    private string shownPluginApprovals = string.Empty;
    private string? pluginApprovalError;

    /// <summary>
    /// 스캔 화면과 같은 승인 목록입니다. 세션이 없으면(설정만 연 경우) 파일을 읽어 보여 주기만
    /// 합니다.
    /// </summary>
    private ScannerPluginTrustStore ScannerPluginTrust()
    {
        pluginApprovalButtons.Clear();
        if (workspaceState?.ScanSessionHost is not { } host || host.Ensure() is not { } session)
        {
            return new ScannerPluginTrustStore();
        }
        if (!ReferenceEquals(observedScannerSession, session))
        {
            DetachScannerSession();
            observedScannerSession = session;
            session.Changed += OnScannerSessionChanged;
        }
        shownPluginApprovals = PendingApprovals(session);
        return host.Trust ?? new ScannerPluginTrustStore();
    }

    private void AddScannerPluginApprovalRow(
        InstalledScannerPlugin plugin,
        ScannerPluginApprovalState state,
        string stateText)
    {
        if (observedScannerSession is not { } session)
        {
            return;
        }
        bool approved = state == ScannerPluginApprovalState.Approved;
        Button button = new()
        {
            Content = AppResources.Get(
                approved ? "scannerPluginRevokeApproval" : "scanPluginApprove",
                "Content"),
            IsEnabled = session.CanChangeApproval,
        };
        button.Click += (_, _) => ChangeScannerPluginApproval(plugin, approve: !approved);
        pluginApprovalButtons.Add(button);
        ScannerPluginSection.Rows.Add(new SettingsRow
        {
            Label = stateText,
            Control = button,
        });
        if (pluginApprovalError is { Length: > 0 } error)
        {
            ScannerPluginSection.Rows.Add(new SettingsFootnote { Text = error });
        }
    }

    private async void ChangeScannerPluginApproval(InstalledScannerPlugin plugin, bool approve)
    {
        if (observedScannerSession is not { CanChangeApproval: true } session)
        {
            return;
        }
        if (approve)
        {
            session.Approve(plugin);
        }
        else
        {
            _ = session.Revoke(plugin);
        }
        pluginApprovalError = workspaceState?.ScanSessionHost?.Trust?.LastWriteError;
        BuildScannerPluginRows();
        // macOS 와 같이 바뀐 승인으로 장치를 다시 찾습니다. 거둔 플러그인의 장치는 여기서 빠집니다.
        await session.RefreshDevicesAsync();
    }

    private void OnScannerSessionChanged(object? sender, EventArgs args)
    {
        _ = sender;
        _ = args;
        _ = DispatcherQueue.TryEnqueue(ShowScannerSessionState);
    }

    /// <summary>
    /// 스캔 진행률도 이 신호로 옵니다. 행을 다시 지으면 실행 파일 해시를 매번 다시 재므로 승인
    /// 목록이 바뀐 때에만 짓고, 나머지는 단추만 켜고 끕니다.
    /// </summary>
    private void ShowScannerSessionState()
    {
        if (observedScannerSession is not { } session)
        {
            return;
        }
        if (!string.Equals(shownPluginApprovals, PendingApprovals(session), StringComparison.Ordinal))
        {
            BuildScannerPluginRows();
            return;
        }
        foreach (Button button in pluginApprovalButtons)
        {
            button.IsEnabled = session.CanChangeApproval;
        }
    }

    private void DetachScannerSession()
    {
        if (observedScannerSession is { } session)
        {
            session.Changed -= OnScannerSessionChanged;
            observedScannerSession = null;
        }
    }

    private static string PendingApprovals(ScanSessionController session) =>
        string.Join('\n', session.PluginsRequiringApproval.Select(plugin => plugin.Manifest.Id));
}
