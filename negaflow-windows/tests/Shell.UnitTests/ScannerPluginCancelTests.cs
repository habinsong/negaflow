using System.Diagnostics;
using static Negaflow.Shell.UnitTests.TestAssert;

namespace Negaflow.Shell.UnitTests;

internal static class ScannerPluginCancelTests
{
    private const string Manifest =
        "{\"schemaVersion\":1,\"protocolVersion\":2,\"id\":\"scanner-cancel\",\"name\":\"Cancel fixture\",\"executable\":\"adapter.cmd\",\"kind\":\"scanner\",\"pluginVersion\":\"1.0\"}";

    public static void Run()
    {
        VerifyListeningPluginStopsByItself();
        VerifyUnawarePluginIsKilledAtOnce();
    }

    // 통로를 듣는 플러그인은 신호를 받고 스스로 끝냅니다. 강제로 내리면 표식이 남지 않습니다.
    private static void VerifyListeningPluginStopsByItself()
    {
        (ScannerPluginProcessResult result, string folder, _) = CancelOnFirstLine(
            "@echo off\r\npowershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"%~dp0adapter.ps1\"\r\n",
            """
            $name = $env:NEGAFLOW_CANCEL_EVENT
            $cancel = [System.Threading.EventWaitHandle]::OpenExisting($name)
            [void][System.Threading.EventWaitHandle]::OpenExisting("$name.ready").Set()
            [Console]::Out.WriteLine('{"type":"progress"}')
            [Console]::Out.Flush()
            if ($cancel.WaitOne(30000)) { Set-Content -LiteralPath (Join-Path $PSScriptRoot 'stopped.txt') 'ok' }
            """);
        try
        {
            Check(result.Status == ScannerPluginProcessStatus.Cancelled &&
                  File.Exists(Path.Combine(folder, "stopped.txt")),
                "scanner_plugin_cancel_lets_a_listening_adapter_stop_itself");
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    // 통로를 모르는 플러그인에는 유예를 주지 않습니다.
    private static void VerifyUnawarePluginIsKilledAtOnce()
    {
        (ScannerPluginProcessResult result, string folder, TimeSpan elapsed) = CancelOnFirstLine(
            "@echo off\r\necho {\"type\":\"progress\"}\r\nping -n 30 127.0.0.1 >nul\r\necho done>\"%~dp0finished.txt\"\r\n",
            script: null);
        try
        {
            Check(result.Status == ScannerPluginProcessStatus.Cancelled &&
                  elapsed < TimeSpan.FromSeconds(10) &&
                  !File.Exists(Path.Combine(folder, "finished.txt")),
                "scanner_plugin_cancel_kills_an_adapter_without_the_channel");
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    private static (ScannerPluginProcessResult Result, string Folder, TimeSpan Elapsed) CancelOnFirstLine(
        string command,
        string? script)
    {
        string root = Path.Combine(Path.GetTempPath(), $"negaflow-cancel-tests-{Guid.NewGuid():N}");
        string folder = Path.Combine(root, "fixture");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "manifest.json"), Manifest);
        File.WriteAllText(Path.Combine(folder, "adapter.cmd"), command);
        if (script is not null)
        {
            File.WriteAllText(Path.Combine(folder, "adapter.ps1"), script);
        }
        InstalledScannerPlugin plugin = ScannerPluginDiscovery.Discover(root)[0];
        using var cancel = new CancellationTokenSource();
        var watch = Stopwatch.StartNew();
        ScannerPluginProcessResult result = ScannerPluginProcessHost.RunAsync(
            plugin,
            plugin.TrustIdentity,
            "detect",
            [],
            null,
            cancellationToken: cancel.Token,
            onStandardOutputLine: _ => cancel.Cancel()).GetAwaiter().GetResult();
        return (result, folder, watch.Elapsed);
    }
}
