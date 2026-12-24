using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent;

/// <summary>화면의 자동 톤·자동 화이트밸런스와 같은 계산을 고르지 않은 사진에도 돌립니다.</summary>
public sealed class AgentAutoAdjust(LibraryHostService library, AutoAdjustCoordinator coordinator, ToneLimits limits)
{
    private readonly DevelopToneEditor editor = new(library, limits);

    public async Task RunAsync(LibraryFrameSnapshot photo, AutoAdjustOperation operation, CancellationToken cancellationToken)
    {
        TaskCompletionSource<AutoAdjustOutcome?> completion = new(TaskCreationOptions.RunContinuationsAsynchronously);
        bool isDelivered = operation == AutoAdjustOperation.Tone
            ? await coordinator.RunToneAsync(photo, outcome => completion.TrySetResult(outcome))
            : await coordinator.RunWhiteBalanceAsync(photo, outcome => completion.TrySetResult(outcome));
        if (!isDelivered)
        {
            completion.TrySetResult(null);
        }
        AutoAdjustOutcome? outcome = await completion.Task.WaitAsync(cancellationToken);
        if (outcome is not { Kind: DevelopExportOutcomeKind.Completed, Settings: { } settings })
        {
            string reason = outcome is null ? "interrupted"
                : outcome.Refusal != DevelopRequestRefusal.None ? outcome.Refusal.ToString()
                : outcome.FaultMessage ?? outcome.Kind.ToString();
            throw new AgentToolException($"auto adjustment failed on {AgentPhotoIndex.Reference(photo.Id)} ({reason})");
        }
        LibraryFrameSnapshot current = library.Frames.FirstOrDefault(frame => frame.Id == photo.Id) ??
            throw new AgentToolException($"{AgentPhotoIndex.Reference(photo.Id)} is no longer in the library");
        AgentDevelopEdit.Check((operation == AutoAdjustOperation.Tone
            ? editor.ApplyAutoTone(current, settings)
            : editor.ApplyAutoWhiteBalance(current, settings)).Error);
    }

    public void Clear(LibraryFrameSnapshot photo, AutoAdjustOperation operation) =>
        AgentDevelopEdit.Check((operation == AutoAdjustOperation.Tone
            ? editor.ResetAutoTone(photo)
            : editor.ResetAutoWhiteBalance(photo)).Error);

    public async Task PickNeutralAsync(LibraryFrameSnapshot photo, (double X, double Y) source, CancellationToken cancellationToken)
    {
        DevelopExportRequest request = DevelopRequestFactory.Create(photo, photo.SourcePath).Request ??
            throw new AgentToolException("this photo cannot be developed yet");
        // 디코더가 화면 스레드(STA)를 받지 않습니다.
        NeutralWhiteBalancePick picked = await Task.Run(
            () => NeutralWhiteBalancePick.Sample(request, source.X, source.Y), cancellationToken);
        if (picked.Outcome != NeutralWhiteBalancePickOutcome.Picked)
        {
            throw new AgentToolException(picked.Outcome == NeutralWhiteBalancePickOutcome.Rejected
                ? "this point is too dark or too bright to read a neutral colour"
                : "the photo could not be read");
        }
        AgentDevelopEdit.Check(editor.ApplyNeutralWhiteBalance(photo, picked.Warmth, picked.Tint).Error);
    }

    public async Task PickFilmBaseAsync(
        LibraryFrameSnapshot photo,
        (double X, double Y) source,
        NegativeLimits negativeLimits,
        CancellationToken cancellationToken)
    {
        DevelopExportRequest request =
            DevelopRequestFactory.Create(photo, photo.SourcePath, uninvertedSource: true).Request ??
            throw new AgentToolException("this photo cannot be developed yet");
        FilmBasePick picked = await Task.Run(
            () => FilmBasePick.Sample(request, source.X, source.Y), cancellationToken);
        if (picked.Outcome != FilmBasePickOutcome.Picked)
        {
            throw new AgentToolException(picked.Outcome == FilmBasePickOutcome.NotFilmBase
                ? "this point is not unexposed film base"
                : "the photo could not be read");
        }
        AgentDevelopEdit.Check(new DevelopBaseEditor(library, negativeLimits)
            .SetManualBase(photo, picked.Red, picked.Green, picked.Blue, resetScale: true).Error);
    }
}
