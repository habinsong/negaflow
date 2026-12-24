using System.Security;

namespace Negaflow.Shell.Develop;

/// <summary>
/// 뒤에서 도는 현상 하나의 스레드 우선순위입니다. 내려 두었다가, 사용자가 그 결과를 기다리면 올립니다.
/// </summary>
/// <remarks>
/// 이웃 사진은 보고 있는 화면을 늦추지 않게 낮은 우선순위로 미리 현상합니다. 사용자가 바로 그 사진을
/// 고르면 선택 렌더가 같은 파일의 디코드 잠금에서 이 스레드를 기다립니다. Windows 잠금은 기다리는 쪽의
/// 우선순위를 물려주지 않으므로, 낮은 채로 두면 CPU 가 바쁠 때 고른 사진까지 함께 밀립니다.
/// </remarks>
public sealed class BackgroundThreadPriority
{
    private readonly Lock gate = new();
    private Thread? worker;
    private ThreadPriority original;
    private bool raised;

    /// <summary>지금 스레드를 내립니다. 이미 기다리는 쪽이 있으면 그대로 둡니다.</summary>
    public void Enter()
    {
        lock (gate)
        {
            worker = Thread.CurrentThread;
            original = worker.Priority;
            if (!raised)
            {
                Set(worker, ThreadPriority.BelowNormal);
            }
        }
    }

    /// <summary>사용자가 이 작업의 결과를 기다립니다. 어느 스레드에서 불러도 됩니다.</summary>
    public void Raise()
    {
        lock (gate)
        {
            raised = true;
            if (worker is { } thread)
            {
                Set(thread, original);
            }
        }
    }

    /// <summary>작업이 끝났습니다. 풀에 돌아갈 스레드를 원래대로 돌려놓습니다.</summary>
    public void Leave()
    {
        lock (gate)
        {
            if (worker is { } thread)
            {
                Set(thread, original);
            }
            worker = null;
        }
    }

    private static void Set(Thread thread, ThreadPriority priority)
    {
        try
        {
            thread.Priority = priority;
        }
        catch (Exception error) when (error is ThreadStateException or SecurityException)
        {
            // 우선순위를 못 바꿔도 현상은 그대로 됩니다.
        }
    }
}
