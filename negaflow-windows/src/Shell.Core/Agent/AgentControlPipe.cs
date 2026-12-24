using System.Buffers;
using System.IO.Pipes;
using System.IO.Pipelines;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading.Channels;

namespace Negaflow.Shell.Agent;

/// <summary>붙어 있는 플러그인 하나. 보내기는 순서대로 한 줄씩 나갑니다.</summary>
public sealed class AgentConnection
{
    private readonly Channel<byte[]> outgoing = Channel.CreateUnbounded<byte[]>(
        new UnboundedChannelOptions { SingleReader = true });

    internal ChannelReader<byte[]> Outgoing => outgoing.Reader;

    public void Send(JsonNode message) =>
        _ = outgoing.Writer.TryWrite(Encoding.UTF8.GetBytes(AgentJson.Text(message) + "\n"));

    internal void Complete() => _ = outgoing.Writer.TryComplete();
}

/// <summary>
/// 같은 사용자만 붙을 수 있는 명명 파이프. JSON 한 줄이 요청이나 답 하나입니다.
/// </summary>
public sealed class AgentControlPipe(
    string name,
    Action<AgentConnection, string> receive,
    Action<AgentConnection> closed) : IDisposable
{
    /// <summary>한 줄의 상한. 끝나지 않는 줄이 앱의 메모리를 채우지 못하게 합니다.</summary>
    internal const int MaximumLineBytes = 16 * 1024 * 1024;

    public const string EnvironmentName = "NEGAFLOW_AGENT_PIPE";

    private readonly CancellationTokenSource lifetime = new();

    /// <summary>계정마다 다른 이름. 파이프 이름은 컴퓨터 전체가 함께 씁니다.</summary>
    public static string DefaultName =>
        Environment.GetEnvironmentVariable(EnvironmentName) is { Length: > 0 } configured
            ? configured
            : $"negaflow-agent-{Environment.UserName}";

    /// <summary>첫 파이프는 바로 엽니다. 이미 다른 앱이 쓰는 이름이면 여기서 알 수 있습니다.</summary>
    public void Start()
    {
        NamedPipeServerStream first = Create(first: true);
        _ = Task.Run(() => AcceptAsync(first, lifetime.Token));
    }

    public void Dispose()
    {
        lifetime.Cancel();
        lifetime.Dispose();
    }

    private NamedPipeServerStream Create(bool first) => new(
        name,
        PipeDirection.InOut,
        NamedPipeServerStream.MaxAllowedServerInstances,
        PipeTransmissionMode.Byte,
        System.IO.Pipes.PipeOptions.Asynchronous | System.IO.Pipes.PipeOptions.CurrentUserOnly |
            (first ? System.IO.Pipes.PipeOptions.FirstPipeInstance : System.IO.Pipes.PipeOptions.None));

    private async Task AcceptAsync(NamedPipeServerStream listening, CancellationToken cancellationToken)
    {
        NamedPipeServerStream? waiting = listening;
        try
        {
            while (waiting is not null)
            {
                await waiting.WaitForConnectionAsync(cancellationToken).ConfigureAwait(false);
                NamedPipeServerStream connected = waiting;
                waiting = null;
                _ = Task.Run(() => ServeAsync(connected, cancellationToken), CancellationToken.None);
                waiting = Create(first: false);
            }
        }
        catch (Exception error) when (error is OperationCanceledException or IOException or UnauthorizedAccessException)
        {
            // 앱이 닫히는 중이거나 파이프를 더 열 수 없습니다. 이미 붙은 연결은 그대로 둡니다.
        }
        finally
        {
            if (waiting is not null)
            {
                await waiting.DisposeAsync().ConfigureAwait(false);
            }
        }
    }

    private async Task ServeAsync(NamedPipeServerStream stream, CancellationToken cancellationToken)
    {
        AgentConnection connection = new();
        await using (stream.ConfigureAwait(false))
        {
            Task writing = WriteAsync(stream, connection, cancellationToken);
            try
            {
                await ReadAsync(stream, connection, cancellationToken).ConfigureAwait(false);
            }
            catch (Exception error) when (error is IOException or OperationCanceledException or InvalidDataException)
            {
                // 플러그인이 닫혔거나 약속한 형식이 아닙니다. 이 연결만 끝냅니다.
            }
            closed(connection);
            connection.Complete();
            await writing.ConfigureAwait(false);
        }
    }

    private async Task ReadAsync(Stream stream, AgentConnection connection, CancellationToken cancellationToken)
    {
        PipeReader reader = PipeReader.Create(stream, new StreamPipeReaderOptions(leaveOpen: true));
        try
        {
            while (true)
            {
                ReadResult result = await reader.ReadAsync(cancellationToken).ConfigureAwait(false);
                ReadOnlySequence<byte> buffer = result.Buffer;
                while (buffer.PositionOf((byte)'\n') is { } end)
                {
                    string line = Encoding.UTF8.GetString(buffer.Slice(0, end));
                    buffer = buffer.Slice(buffer.GetPosition(1, end));
                    if (line.Length > 0)
                    {
                        receive(connection, line);
                    }
                }
                if (buffer.Length > MaximumLineBytes)
                {
                    throw new InvalidDataException("line too long");
                }
                reader.AdvanceTo(buffer.Start, buffer.End);
                if (result.IsCompleted)
                {
                    return;
                }
            }
        }
        finally
        {
            await reader.CompleteAsync().ConfigureAwait(false);
        }
    }

    private static async Task WriteAsync(Stream stream, AgentConnection connection, CancellationToken cancellationToken)
    {
        try
        {
            await foreach (byte[] line in connection.Outgoing.ReadAllAsync(cancellationToken).ConfigureAwait(false))
            {
                await stream.WriteAsync(line, cancellationToken).ConfigureAwait(false);
            }
        }
        catch (Exception error) when (error is IOException or OperationCanceledException or ObjectDisposedException)
        {
            // 받는 쪽이 사라졌습니다. 읽기 쪽이 연결을 닫습니다.
        }
    }
}
