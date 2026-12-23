namespace Negaflow.Shell;

/// <summary>
/// 플러그인에 정상 취소를 청하는 통로입니다.
/// </summary>
/// <remarks>
/// 콘솔 제어 이벤트는 앱까지 끄는 것이 실기에서 확인돼 쓰지 않습니다. 대신 이름 있는 이벤트 둘을
/// 만듭니다. 플러그인은 <c>NEGAFLOW_CANCEL_EVENT</c> 를 보고 기다리기 시작하면서 <c>.ready</c> 를
/// 신호합니다. 그것이 서 있을 때만 유예를 줍니다 — 이 통로를 모르는 플러그인은 지금처럼 바로
/// 내립니다.
/// </remarks>
internal sealed class ScannerPluginCancelChannel : IDisposable
{
    public const string VariableName = "NEGAFLOW_CANCEL_EVENT";

    private readonly EventWaitHandle request;
    private readonly EventWaitHandle ready;

    public ScannerPluginCancelChannel()
    {
        Name = $@"Local\negaflow-scanner-cancel-{Guid.NewGuid():N}";
        request = new EventWaitHandle(false, EventResetMode.ManualReset, Name);
        ready = new EventWaitHandle(false, EventResetMode.ManualReset, Name + ".ready");
    }

    public string Name { get; }

    /// <summary>받을 준비를 알린 플러그인이면 취소를 신호하고 <c>true</c>.</summary>
    public bool TryRequest() => ready.WaitOne(0) && request.Set();

    public void Dispose()
    {
        request.Dispose();
        ready.Dispose();
    }
}
