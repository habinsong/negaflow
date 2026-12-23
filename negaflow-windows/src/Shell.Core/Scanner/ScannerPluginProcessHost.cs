using System.ComponentModel;
using System.Diagnostics;
using System.Text;

namespace Negaflow.Shell;

public enum ScannerPluginProcessStatus
{
    Succeeded,
    LaunchFailed,
    Untrusted,
    TimedOut,
    Cancelled,
    OutputLimitExceeded,
    Failed,
}

public sealed record ScannerPluginProcessResult(
    ScannerPluginProcessStatus Status,
    int? ExitCode,
    IReadOnlyList<string> StandardOutputLines,
    string StandardError)
{
    public bool IsSuccess => Status == ScannerPluginProcessStatus.Succeeded && ExitCode == 0;
}

public sealed record ScannerPluginProcessLimits(
    TimeSpan WallTimeout,
    int MaximumStandardOutputBytes,
    int MaximumStandardErrorBytes,
    int MaximumStandardOutputLineBytes,
    TimeSpan CancelGrace = default)
{
    public static ScannerPluginProcessLimits ForOperation(string operation) => operation switch
    {
        // **찾기는 15 초 안에 답이 납니다.** 실기 기록에서 성공한 찾기는 전부 1.2 초 안에
        // 끝났습니다(가장 느린 것이 0.43 초). 90 초는 장치가 물렸을 때 그 시간 내내 "스캐너를
        // 찾는 중" 만 띄우고 사용자가 할 수 있는 일이 없게 만들었을 뿐입니다. 가장 느린 성공의
        // 서른 배를 주고, 그 안에 답이 없으면 물린 것으로 보고 사유를 진단에 남깁니다.
        // 마지막 값은 정상 취소를 청한 뒤 강제로 내리기까지의 유예입니다. 스캔은 플러그인이
        // scanimage 에 주는 15 초보다 길어야 합니다.
        "detect" => new(
            TimeSpan.FromSeconds(15), 4 * 1024 * 1024, 512 * 1024, 256 * 1024, TimeSpan.FromSeconds(3)),
        "capabilities" => new(
            TimeSpan.FromSeconds(180), 4 * 1024 * 1024, 512 * 1024, 256 * 1024, TimeSpan.FromSeconds(3)),
        "scan" => new(
            TimeSpan.FromHours(2), 8 * 1024 * 1024, 512 * 1024, 256 * 1024, TimeSpan.FromSeconds(20)),
        _ => throw new ArgumentOutOfRangeException(nameof(operation)),
    };
}

// The app never inherits a shell command string from an adapter. Arguments stay structured,
// process output is bounded while it is read, and a cancellation/timeout kills the complete
// child tree rather than leaving a driver helper attached to the session.
public static class ScannerPluginProcessHost
{
    /// <summary>BOM 없는 UTF-8. 플러그인 wire 계약의 인코딩입니다.</summary>
    private static readonly Encoding Utf8 = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);

    public static async Task<ScannerPluginProcessResult> RunAsync(
        InstalledScannerPlugin plugin,
        ScannerPluginTrustIdentity approvedIdentity,
        string operation,
        IReadOnlyList<string> arguments,
        string? standardInput,
        ScannerPluginProcessLimits? limits = null,
        CancellationToken cancellationToken = default,
        Action<string>? onStandardOutputLine = null)
    {
        ArgumentNullException.ThrowIfNull(plugin);
        ArgumentNullException.ThrowIfNull(approvedIdentity);
        ArgumentException.ThrowIfNullOrWhiteSpace(operation);
        ArgumentNullException.ThrowIfNull(arguments);
        if (!ScannerPluginDiscovery.HasCurrentTrustIdentity(plugin, approvedIdentity))
        {
            // 실행 직전에 파일 바이트를 다시 확인합니다. 여기서 막히면 화면에는
            // ProcessFailed 로만 보이므로, 무엇이 달라졌는지 여기서만 알 수 있습니다.
            ScannerPluginTrustIdentity? current = ScannerPluginDiscovery.CurrentTrustIdentity(plugin);
            ScannerDiagnosticsLog.Write(
                $"plugin UNTRUSTED operation={operation} id={plugin.Manifest.Id} " +
                $"approvedVersion={approvedIdentity.PluginVersion ?? "-"} " +
                $"currentVersion={current?.PluginVersion ?? "-"} " +
                $"manifestSha approved={Short(approvedIdentity.ManifestSha256)} " +
                $"current={Short(current?.ManifestSha256)} " +
                $"exeSha approved={Short(approvedIdentity.ExecutableSha256)} " +
                $"current={Short(current?.ExecutableSha256)}");
            return new(ScannerPluginProcessStatus.Untrusted, null, [], string.Empty);
        }

        ScannerPluginProcessLimits effectiveLimits = limits ??
            ScannerPluginProcessLimits.ForOperation(operation);
        if (effectiveLimits.WallTimeout <= TimeSpan.Zero ||
            effectiveLimits.MaximumStandardOutputBytes <= 0 ||
            effectiveLimits.MaximumStandardErrorBytes <= 0 ||
            effectiveLimits.MaximumStandardOutputLineBytes <= 0)
        {
            throw new ArgumentOutOfRangeException(nameof(limits));
        }

        using var timeout = new CancellationTokenSource(effectiveLimits.WallTimeout);
        using var cancelled = CancellationTokenSource.CreateLinkedTokenSource(
            cancellationToken, timeout.Token);
        ProcessStartInfo startInfo = new(plugin.ExecutablePath)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = standardInput is not null,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            WorkingDirectory = Path.GetDirectoryName(plugin.ExecutablePath)!,
            // **셋 다 UTF-8 로 못 박습니다.** 지정하지 않으면 .NET 이 콘솔 코드 페이지를
            // 씁니다 — 이 기기에서는 CP949 입니다. 플러그인 wire 계약은 UTF-8 JSON 이므로,
            // 스캔 목적지에 비ASCII 가 들어가는 순간(기본 롤 폴더가 한국어 "무제 필름")
            // 요청이 UTF-8 이 아닌 바이트로 나갑니다. 받는 쪽은 그것을 UTF-8 로 읽습니다.
            // 응답도 마찬가지로 UTF-8 이라, 읽는 인코딩이 다르면 진단 문구가 깨집니다.
            // macOS 는 `Data` 를 그대로 파이프에 쓰므로 이 문제가 없습니다.
            StandardInputEncoding = standardInput is null ? null : Utf8,
            StandardOutputEncoding = Utf8,
            StandardErrorEncoding = Utf8,
        };
        startInfo.ArgumentList.Add(operation);
        foreach (string argument in arguments)
        {
            if (argument.IndexOf('\0') >= 0)
            {
                throw new ArgumentException("Plugin arguments cannot contain NUL.", nameof(arguments));
            }
            startInfo.ArgumentList.Add(argument);
        }

        using var cancelChannel = new ScannerPluginCancelChannel();
        startInfo.Environment[ScannerPluginCancelChannel.VariableName] = cancelChannel.Name;
        // 적외선 패스만 실패하면 컬러 결과를 `infraredFailure` 와 함께 받겠다는 뜻입니다.
        startInfo.Environment["NEGAFLOW_ACCEPT_IR_FAILURE"] = "1";

        using Process process = new() { StartInfo = startInfo, EnableRaisingEvents = true };
        try
        {
            if (!process.Start())
            {
                return new(ScannerPluginProcessStatus.LaunchFailed, null, [], string.Empty);
            }
            // 앱이 **강제로** 죽어도 이 자식과 그 자손이 같이 죽게 묶습니다. 안 묶으면
            // 플러그인의 자식 프로세스가 고아로 남아 USB 스캐너를 물고, 다음 실행의 장치 탐색이
            // 90초 시간 초과로 "스캐너 없음" 이 됩니다.
            ScannerPluginJobObject.Bind(process);
        }
        catch (Win32Exception error)
        {
            ScannerDiagnosticsLog.Write(
                $"plugin LAUNCH-FAILED operation={operation} {plugin.ExecutablePath} " +
                $"Win32 0x{error.NativeErrorCode:X8} {error.Message}");
            return new(ScannerPluginProcessStatus.LaunchFailed, null, [], string.Empty);
        }
        catch (InvalidOperationException error)
        {
            ScannerDiagnosticsLog.Write(
                $"plugin LAUNCH-FAILED operation={operation} {plugin.ExecutablePath} " +
                $"{error.GetType().Name} {error.Message}");
            return new(ScannerPluginProcessStatus.LaunchFailed, null, [], string.Empty);
        }

        // 취소·시간 초과 뒤에도 유예 동안은 출력을 계속 비웁니다. 파이프가 차면 플러그인이
        // 정리를 끝내지 못합니다. 그 사이에 온 진행률은 듣는 쪽에 넘기지 않습니다.
        using var readers = new CancellationTokenSource();
        using CancellationTokenRegistration drainLimit = cancelled.Token.Register(
            () => readers.CancelAfter(effectiveLimits.CancelGrace + TimeSpan.FromSeconds(5)));
        Action<string>? forwardLine = onStandardOutputLine is null
            ? null
            : line =>
            {
                if (!cancelled.IsCancellationRequested)
                {
                    onStandardOutputLine(line);
                }
            };
        Task<StandardOutput> outputTask = ReadStandardOutputAsync(
            process.StandardOutput,
            effectiveLimits.MaximumStandardOutputBytes,
            effectiveLimits.MaximumStandardOutputLineBytes,
            readers.Token,
            forwardLine);
        Task<string> errorTask = ReadBoundedTextAsync(
            process.StandardError,
            effectiveLimits.MaximumStandardErrorBytes,
            readers.Token);
        try
        {
            if (standardInput is not null)
            {
                await process.StandardInput.WriteAsync(standardInput.AsMemory(), cancelled.Token);
                await process.StandardInput.FlushAsync(cancelled.Token);
                process.StandardInput.Close();
            }

            Task exitTask = process.WaitForExitAsync(cancelled.Token);
            while (!exitTask.IsCompleted)
            {
                Task completed = await Task.WhenAny(exitTask, outputTask, errorTask);
                if (completed == outputTask && outputTask.IsFaulted)
                {
                    await outputTask;
                }
                if (completed == errorTask && errorTask.IsFaulted)
                {
                    await errorTask;
                }
                if (completed != exitTask && !outputTask.IsFaulted && !errorTask.IsFaulted)
                {
                    await exitTask;
                }
            }
            await exitTask;
            StandardOutput output = await outputTask;
            string error = await errorTask;
            return new(
                process.ExitCode == 0 ? ScannerPluginProcessStatus.Succeeded : ScannerPluginProcessStatus.Failed,
                process.ExitCode,
                output.Lines,
                error);
        }
        catch (OutputLimitException)
        {
            StopProcessTree(process);
            await DrainAfterStopAsync(outputTask, errorTask);
            return new(ScannerPluginProcessStatus.OutputLimitExceeded, ExitCode(process), [], string.Empty);
        }
        catch (OperationCanceledException) when (timeout.IsCancellationRequested)
        {
            await StopAsync(process, cancelChannel, effectiveLimits.CancelGrace);
            await DrainAfterStopAsync(outputTask, errorTask);
            return new(ScannerPluginProcessStatus.TimedOut, ExitCode(process), [], string.Empty);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            await StopAsync(process, cancelChannel, effectiveLimits.CancelGrace);
            await DrainAfterStopAsync(outputTask, errorTask);
            return new(ScannerPluginProcessStatus.Cancelled, ExitCode(process), [], string.Empty);
        }
        catch (IOException)
        {
            StopProcessTree(process);
            await DrainAfterStopAsync(outputTask, errorTask);
            return new(ScannerPluginProcessStatus.Failed, ExitCode(process), [], string.Empty);
        }
    }

    private static string Short(string? sha) =>
        string.IsNullOrEmpty(sha) ? "-" : sha[..Math.Min(12, sha.Length)];

    /// <param name="onLine">
    /// 줄이 하나 완성될 때마다 부릅니다. **진행률이 살아 있으려면 이것이 필요합니다** — 앞 판은
    /// 프로세스가 끝난 뒤에야 stdout 전체를 넘겼고, 그러면 진행 이벤트는 이미 지나간 이야기라
    /// 화면에 그릴 수가 없었습니다. 여기서 넘겨도 목록에는 그대로 쌓이므로 계약은 그대로입니다.
    /// </param>
    private static async Task<StandardOutput> ReadStandardOutputAsync(
        StreamReader reader,
        int maximumBytes,
        int maximumLineBytes,
        CancellationToken cancellationToken,
        Action<string>? onLine = null)
    {
        var lines = new List<string>();
        var line = new StringBuilder();
        var buffer = new char[4096];
        int consumed = 0;
        while (true)
        {
            int count = await reader.ReadAsync(buffer.AsMemory(), cancellationToken);
            if (count == 0)
            {
                if (line.Length != 0)
                {
                    CommitLine(line, lines, ref consumed, maximumBytes, maximumLineBytes, onLine);
                }
                return new(lines);
            }

            for (int index = 0; index < count; ++index)
            {
                if (buffer[index] == '\n')
                {
                    CommitLine(line, lines, ref consumed, maximumBytes, maximumLineBytes, onLine);
                    continue;
                }
                // A UTF-8 scalar takes at least one byte. This caps storage before a newline
                // appears; the exact UTF-8 byte budget is checked when the line is committed.
                if (line.Length >= maximumLineBytes)
                {
                    throw new OutputLimitException();
                }
                line.Append(buffer[index]);
            }
        }
    }

    private static void CommitLine(
        StringBuilder pending,
        List<string> lines,
        ref int consumed,
        int maximumBytes,
        int maximumLineBytes,
        Action<string>? onLine = null)
    {
        if (pending.Length != 0 && pending[^1] == '\r')
        {
            --pending.Length;
        }
        string line = pending.ToString();
        pending.Clear();
        int lineBytes = Encoding.UTF8.GetByteCount(line) + 1;
        if (lineBytes > maximumLineBytes || lineBytes > maximumBytes - consumed)
        {
            throw new OutputLimitException();
        }
        consumed += lineBytes;
        lines.Add(line);
        // 듣는 쪽이 던지면 스캔이 끊깁니다. 진행률 표시가 스캔을 죽여서는 안 됩니다.
        try
        {
            onLine?.Invoke(line);
        }
        catch (Exception error)
        {
            ScannerDiagnosticsLog.Write($"progress listener threw: {error.GetType().Name} {error.Message}");
        }
    }

    private static async Task<string> ReadBoundedTextAsync(
        StreamReader reader,
        int maximumBytes,
        CancellationToken cancellationToken)
    {
        var output = new StringBuilder();
        var buffer = new char[4096];
        int consumed = 0;
        while (true)
        {
            int count = await reader.ReadAsync(buffer.AsMemory(), cancellationToken);
            if (count == 0)
            {
                return output.ToString();
            }

            int bytes = Encoding.UTF8.GetByteCount(buffer.AsSpan(0, count));
            if (bytes > maximumBytes - consumed)
            {
                throw new OutputLimitException();
            }
            consumed += bytes;
            output.Append(buffer, 0, count);
        }
    }

    /// <summary>
    /// 정상 취소를 먼저 청하고, 유예 안에 끝나지 않으면 프로세스 나무를 내립니다.
    /// </summary>
    /// <remarks>
    /// 강제 종료는 <c>sane_cancel()</c> 을 부르지 않으므로 취소 뒤 스캐너가 물릴 수 있습니다.
    /// 통로(<see cref="ScannerPluginCancelChannel"/>)를 받을 준비를 알린 플러그인은 그 전에 스스로
    /// 정리합니다.
    /// </remarks>
    private static async Task StopAsync(
        Process process,
        ScannerPluginCancelChannel cancelChannel,
        TimeSpan grace)
    {
        if (grace > TimeSpan.Zero && ExitCode(process) is null && cancelChannel.TryRequest())
        {
            using var limit = new CancellationTokenSource(grace);
            try
            {
                await process.WaitForExitAsync(limit.Token);
                return;
            }
            catch (OperationCanceledException)
            {
                ScannerDiagnosticsLog.Write("the plugin did not stop within the cancel grace");
            }
        }
        StopProcessTree(process);
    }

    /// <summary>
    /// 플러그인 프로세스 나무를 내립니다.
    /// </summary>
    /// <remarks>
    /// **콘솔 제어 이벤트로 정상 종료를 청하는 길은 쓰지 않습니다.**
    ///
    /// 그러려면 플러그인이 만들어 둔 콘솔에 우리도 잠시 붙어야 하는데, 그 콘솔로 보낸 신호는
    /// 붙어 있는 <b>모두</b>에게 갑니다 - 앱 자신을 포함해서. 처리기를 달아 삼키게 해도 실기에서
    /// 앱이 그대로 꺼졌습니다(두 번 확인). 하네스에서는 삼켜졌으므로 앱 안에서만 다른 조건이
    /// 있다는 뜻입니다. 정상 취소는 <see cref="StopAsync"/> 의 이벤트 통로로만 청합니다.
    /// </remarks>
    private static void StopProcessTree(Process process)
    {
        try
        {
            if (!process.HasExited)
            {
                ScannerDiagnosticsLog.Write("stopping the plugin tree");
                process.Kill(entireProcessTree: true);
            }
        }
        catch (InvalidOperationException)
        {
        }
        catch (Win32Exception)
        {
        }
    }

    private static int? ExitCode(Process process)
    {
        try
        {
            return process.HasExited ? process.ExitCode : null;
        }
        catch (InvalidOperationException)
        {
            return null;
        }
    }

    private static async Task DrainAfterStopAsync(params Task[] tasks)
    {
        try
        {
            await Task.WhenAll(tasks);
        }
        catch (Exception error) when (error is OperationCanceledException or OutputLimitException)
        {
        }
    }

    private sealed record StandardOutput(IReadOnlyList<string> Lines);

    private sealed class OutputLimitException : Exception
    {
    }
}
