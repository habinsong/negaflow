using Negaflow.Shell.Develop;
using static Negaflow.Shell.UnitTests.TestAssert;

namespace Negaflow.Shell.UnitTests;

internal static class BackgroundThreadPriorityTests
{
    internal static void Run()
    {
        // 이웃을 예열하는 동안에는 낮고, 그 사진을 고르면 끝나기 전에 원래대로 올라와야 합니다.
        BackgroundThreadPriority priority = new();
        using ManualResetEventSlim entered = new();
        using ManualResetEventSlim finish = new();
        ThreadPriority afterLeave = ThreadPriority.Lowest;
        Thread worker = new(() =>
        {
            priority.Enter();
            entered.Set();
            finish.Wait(5000);
            priority.Leave();
            afterLeave = Thread.CurrentThread.Priority;
        });
        worker.Start();
        Check(entered.Wait(5000), "warm_priority_entered");
        Check(worker.Priority == ThreadPriority.BelowNormal, "warm_priority_starts_low");
        priority.Raise();
        Check(worker.Priority == ThreadPriority.Normal, "warm_priority_rises_when_user_waits");
        finish.Set();
        worker.Join();
        Check(afterLeave == ThreadPriority.Normal, "warm_priority_restored_after_work");

        // 끝난 작업을 뒤늦게 올려도 그 스레드를 건드리지 않습니다.
        BackgroundThreadPriority finished = new();
        ThreadPriority reused = ThreadPriority.Normal;
        Thread other = new(() =>
        {
            finished.Enter();
            finished.Leave();
            Thread.CurrentThread.Priority = ThreadPriority.AboveNormal;
            finished.Raise();
            reused = Thread.CurrentThread.Priority;
        });
        other.Start();
        other.Join();
        Check(reused == ThreadPriority.AboveNormal, "warm_priority_ignores_finished_worker");

        // 시작하기 전에 이미 기다리고 있으면 내리지 않습니다.
        BackgroundThreadPriority awaited = new();
        awaited.Raise();
        ThreadPriority started = ThreadPriority.Lowest;
        Thread late = new(() =>
        {
            awaited.Enter();
            started = Thread.CurrentThread.Priority;
            awaited.Leave();
        });
        late.Start();
        late.Join();
        Check(started == ThreadPriority.Normal, "warm_priority_stays_when_already_awaited");
    }
}
