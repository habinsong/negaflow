namespace Negaflow.Shell.Develop;

/// <summary>
/// 나가지 못한 것 하나와 그 이유입니다. 이름이 비어 있으면 사진 하나가 아니라 내보내기 전체를 막은
/// 이유입니다.
/// </summary>
public sealed record ExportFailure(string Name, string Reason);

/// <summary>마지막 내보내기에서 나가지 못한 것들입니다.</summary>
/// <param name="Retry">실패한 출력만 다시 냅니다. 다시 낼 출력이 없으면 비어 있습니다.</param>
public sealed record ExportFailureReport(
    IReadOnlyList<ExportFailure> Items,
    Func<Task>? Retry = null);
