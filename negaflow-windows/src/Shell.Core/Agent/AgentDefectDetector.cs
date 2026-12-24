using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent;

/// <summary>화면의 자동·가이드와 같은 검출을 돌리고 찾은 결함을 바로 지웁니다.</summary>
internal sealed class AgentDefectDetector(LibraryHostService library, GrainMendDetectCoordinator coordinator)
{
    private readonly DevelopDefectEditor editor = new(library);

    /// <summary>지운 결함의 분류별 개수를 돌려줍니다. 없으면 빈 묶음입니다.</summary>
    public async Task<JsonObject> DetectAsync(
        LibraryFrameSnapshot frame,
        DefectRect area,
        bool automatic,
        double? sensitivity,
        bool detectsMicroSpecks,
        IReadOnlyCollection<DefectClassification> skip,
        CancellationToken cancellationToken)
    {
        // 도구는 0…1 로 받고 슬라이더 값으로 옮깁니다.
        double slider = sensitivity is { } value
            ? GrainMendSensitivity.Minimum + (value * (GrainMendSensitivity.Maximum - GrainMendSensitivity.Minimum))
            : GrainMendSensitivity.Default;
        _ = library.YieldInfraredCleanToManualTool(frame.Id);
        using DevelopRun run = new();
        using CancellationTokenRegistration cancel = cancellationToken.Register(run.Cancel);
        TaskCompletionSource<GrainMendDetectOutcome?> completion = new(TaskCreationOptions.RunContinuationsAsynchronously);
        bool isDelivered = await coordinator.RunAsync(
            frame,
            area,
            GrainMendSensitivity.ToDetectionOptions(slider, automatic, detectsMicroSpecks),
            outcome => completion.TrySetResult(outcome),
            run);
        if (!isDelivered)
        {
            completion.TrySetResult(null);
        }
        using GrainMendDetectOutcome? outcome = await completion.Task;
        cancellationToken.ThrowIfCancellationRequested();
        if (outcome is null || outcome.Kind != DevelopExportOutcomeKind.Completed)
        {
            string reason = outcome is null ? "interrupted"
                : outcome.Refusal != DevelopRequestRefusal.None ? outcome.Refusal.ToString()
                : outcome.FaultMessage ?? outcome.Kind.ToString();
            throw new AgentToolException(
                $"defect detection failed on {AgentPhotoIndex.Reference(frame.Id)} ({reason})");
        }
        if (outcome.ReviewProposal is not { } proposal)
        {
            return [];
        }
        using GrainMendReviewSession? review = GrainMendReviewSession.TryCreate(
            proposal, automatic, outcome.AutomaticFalsePositiveRisk);
        if (review is null || outcome.DetectionToken is not { } token)
        {
            return [];
        }
        JsonObject found = [];
        foreach (GrainMendClassSummary summary in review.ClassSummaries())
        {
            if (skip.Contains(summary.Classification))
            {
                _ = review.ToggleClass(summary.Classification);
            }
            else
            {
                found[AgentJson.Name(summary.Classification)] = summary.Count;
            }
        }
        if (found.Count == 0)
        {
            return [];
        }
        DefectEditItem? accepted = await Task.Run(review.BuildAcceptedEdit, cancellationToken);
        if (accepted is null)
        {
            return [];
        }
        AgentDevelopEdit.Check(editor.AcceptRegion(frame, accepted, token, frame.DefectRecipe).Error);
        return found;
    }
}
