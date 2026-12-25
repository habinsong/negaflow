using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text.Json.Nodes;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Negaflow.Interop;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Diagnostics;
using Negaflow.Shell.Library;
using Negaflow.Shell.Localization;
using Negaflow.Shell.Views;

namespace Negaflow.Shell.Agent;

/// <summary>
/// negaflow-mcp 플러그인의 설치·승인·실행을 맡습니다. 플러그인이 없으면 N 단추도, 제어 통로도 없습니다.
/// </summary>
internal sealed class AgentController : IAgentApplication, IDisposable
{
    private const string TrustFileName = "agent-plugin-trust.json";
    private const string DataVariable = "NEGAFLOW_AGENT_DATA";

    /// <summary>설치 파일이 파일을 다 풀 때까지 기다리는 시간입니다.</summary>
    private static readonly TimeSpan SettleTime = TimeSpan.FromMilliseconds(600);

    private readonly WorkspaceShellView shell;
    private readonly WorkspacePresentationState state;
    private readonly LibraryHostService library;
    private readonly ThumbnailService? thumbnails;
    private readonly IUiDispatcher dispatcher;
    private readonly ScannerPluginTrustStore trust;
    private readonly DispatcherQueueTimer settle;
    private AgentControlServer? server;
    private FileSystemWatcher? watcher;
    private bool disposed;

    public AgentController(
        WorkspaceShellView shell,
        WorkspacePresentationState state,
        LibraryHostService library,
        ThumbnailService? thumbnails,
        IUiDispatcher dispatcher)
    {
        this.shell = shell;
        this.state = state;
        this.library = library;
        this.thumbnails = thumbnails;
        this.dispatcher = dispatcher;
        trust = new ScannerPluginTrustStore(
            Path.Combine(Path.GetDirectoryName(ScannerPluginDiscovery.DefaultPluginDirectory)!, TrustFileName));
        settle = shell.DispatcherQueue.CreateTimer();
        settle.Interval = SettleTime;
        settle.IsRepeating = false;
        settle.Tick += (_, _) => Refresh();
    }

    public event EventHandler? PluginChanged;

    public InstalledScannerPlugin? Plugin { get; private set; }

    /// <summary>설치·삭제는 앱을 켜 둔 채로도 일어납니다. 폴더가 바뀌거나 창이 앞으로 오면 다시 봅니다.</summary>
    public async void Refresh()
    {
        if (disposed)
        {
            return;
        }
        WatchPluginFolder();
        InstalledScannerPlugin? found = await Task.Run(() =>
            ScannerPluginDiscovery.Discover(kind: ScannerPluginManifest.AgentKind).FirstOrDefault());
        if (disposed)
        {
            return;
        }
        if (Plugin != found)
        {
            Plugin = found;
            PluginChanged?.Invoke(this, EventArgs.Empty);
        }
        if (found is not null && trust.StateFor(found) == ScannerPluginApprovalState.Approved)
        {
            StartServer();
        }
        else
        {
            StopServer();
        }
    }

    /// <summary>N 단추입니다. 처음 여는 플러그인은 스캐너 플러그인처럼 승인을 받습니다.</summary>
    public async Task OpenWindowAsync()
    {
        if (Plugin is not { } plugin)
        {
            return;
        }
        if (trust.StateFor(plugin) != ScannerPluginApprovalState.Approved)
        {
            if (!await ConfirmApprovalAsync(plugin))
            {
                return;
            }
            trust.Approve(plugin);
            if (trust.StateFor(plugin) != ScannerPluginApprovalState.Approved)
            {
                AppStatusMessage.Shared.Post(trust.LastWriteError ?? plugin.Manifest.Name);
                Refresh();
                return;
            }
        }
        StartServer();
        Launch(plugin);
    }

    JsonObject IAgentApplication.Describe() => AgentJson.Fields(
        ("language", AppResources.DisplayLanguage),
        ("appearance", shell.ActualTheme == ElementTheme.Dark ? "dark" : "light"),
        ("bundle", null));

    bool IAgentApplication.AllowsChanges => library.State == LibraryHostState.Open;

    Task<bool> IAgentApplication.ConfirmAsync(string? action, string detail)
    {
        string language = AppResources.DisplayLanguage;
        string?[] lines = [action is null ? null : AgentApprovalText.Text(action, language), detail];
        return ShowDialogAsync(
            AgentApprovalText.Text(AgentApprovalText.Title, language),
            string.Join('\n', lines.OfType<string>()),
            AgentApprovalText.Text(AgentApprovalText.Allow, language),
            ContentDialogButton.Close);
    }

    public void Dispose()
    {
        disposed = true;
        settle.Stop();
        watcher?.Dispose();
        watcher = null;
        StopServer();
    }

    private void OnThemeChanged(FrameworkElement sender, object args) => server?.AnnounceApplication();

    private void OnLanguageChanged(object? sender, EventArgs args) => server?.AnnounceApplication();

    private Task<bool> ConfirmApprovalAsync(InstalledScannerPlugin plugin) => ShowDialogAsync(
        plugin.Manifest.Name,
        string.Join('\n', new[]
        {
            plugin.Manifest.PluginVersion is { Length: > 0 } version
                ? $"{AppResources.Get("scannerPluginVersion", "Text")} {version}"
                : null,
            plugin.ExecutablePath,
        }.OfType<string>()),
        AppResources.Get("scanPluginApprove", "Content"),
        ContentDialogButton.Primary);

    private async Task<bool> ShowDialogAsync(
        string title, string detail, string allow, ContentDialogButton preferred)
    {
        if (shell.XamlRoot is not { } root)
        {
            return false;
        }
        ContentDialog dialog = new()
        {
            XamlRoot = root,
            RequestedTheme = shell.ActualTheme,
            Title = title,
            Content = new TextBlock { Text = detail, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true },
            PrimaryButtonText = allow,
            CloseButtonText = AppResources.Get("commonCancel", "Content"),
            DefaultButton = preferred,
        };
        try
        {
            return await dialog.ShowAsync() == ContentDialogResult.Primary;
        }
        catch (System.Runtime.InteropServices.COMException)
        {
            // 다른 대화상자가 이미 떠 있습니다. 묻지 못했으면 허락하지 않은 것입니다.
            return false;
        }
    }

    private void StartServer()
    {
        if (server is not null)
        {
            return;
        }
        ToneLimits toneLimits;
        NegativeLimits negativeLimits;
        try
        {
            toneLimits = ToneLimits.Read();
            negativeLimits = NegativeLimits.Read();
        }
        catch (NativeBootstrapException)
        {
            return;
        }
        NativeDevelopExporterAdapter exporter = new();
        AgentWorkspace workspace = new(shell, state, library);
        AgentSurroundings surroundings = new(
            library,
            workspace,
            new AgentPreferences(shell, state),
            new AgentPresets(shell),
            new AgentExporter(shell, state),
            new AgentScanner(shell, library),
            new AgentImages(),
            new AgentRendering(library, thumbnails),
            new AutoAdjustCoordinator(exporter, dispatcher),
            new GrainMendDetectCoordinator(exporter, dispatcher),
            toneLimits,
            negativeLimits);
        server = new AgentControlServer(
            this, library, AgentToolbox.Create(surroundings, new AgentPhotoIndex(library, workspace)), dispatcher,
            AgentControlPipe.DefaultName);
        server.Start();
        shell.ActualThemeChanged += OnThemeChanged;
        AppResources.LanguageChanged += OnLanguageChanged;
    }

    private void StopServer()
    {
        shell.ActualThemeChanged -= OnThemeChanged;
        AppResources.LanguageChanged -= OnLanguageChanged;
        server?.Dispose();
        server = null;
    }

    private void Launch(InstalledScannerPlugin plugin)
    {
        ProcessStartInfo start = new(plugin.ExecutablePath)
        {
            UseShellExecute = false,
            WorkingDirectory = Path.GetDirectoryName(plugin.ExecutablePath)!,
        };
        start.Environment[AgentControlPipe.EnvironmentName] = AgentControlPipe.DefaultName;
        if (Environment.GetEnvironmentVariable(DataVariable) is { Length: > 0 } data)
        {
            start.Environment[DataVariable] = data;
        }
        try
        {
            using Process? process = Process.Start(start);
        }
        catch (Exception error) when (error is Win32Exception or InvalidOperationException)
        {
            AppStatusMessage.Shared.Post(error.Message);
        }
    }

    private void WatchPluginFolder()
    {
        string folder = ScannerPluginDiscovery.DefaultPluginDirectory;
        if (watcher is not null || !Directory.Exists(folder))
        {
            return;
        }
        FileSystemWatcher created = new(folder)
        {
            IncludeSubdirectories = true,
            NotifyFilter = NotifyFilters.DirectoryName | NotifyFilters.FileName | NotifyFilters.LastWrite,
        };
        created.Changed += OnFolderChanged;
        created.Created += OnFolderChanged;
        created.Deleted += OnFolderChanged;
        created.Renamed += OnFolderChanged;
        created.EnableRaisingEvents = true;
        watcher = created;
    }

    private void OnFolderChanged(object sender, FileSystemEventArgs args) => shell.DispatcherQueue.TryEnqueue(() =>
    {
        if (!disposed)
        {
            settle.Stop();
            settle.Start();
        }
    });
}
