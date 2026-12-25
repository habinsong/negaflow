namespace Negaflow.Shell.Agent;

/// <summary>도구가 쓰는 앱 화면. 세 작업 화면을 들고 있는 쪽이 구현합니다.</summary>
public interface IAgentWorkspace
{
    WorkspaceModule Tab { get; set; }

    bool IsLibraryReady { get; }

    bool HasScanner { get; }

    /// <summary>가져온 사진을 곧바로 현상하는 설정.</summary>
    bool DevelopsImports { get; }

    /// <summary>화면 아래에 마지막으로 뜬 알림. 없으면 빈 문자열입니다.</summary>
    string Message { get; }

    /// <summary>지금 떠 있는 알림이 오류이면 그 글입니다.</summary>
    string? Error { get; }

    void Select(IReadOnlyList<string> frameIds);

    /// <summary>화면에 보이는 차례의 사진. 폴더로 묶어 보는 중이면 열려 있는 사진의 폴더입니다.</summary>
    IReadOnlyList<string> Shown { get; }

    /// <summary>사진 목록이 바뀐 뒤 세 화면의 목록을 다시 맞춥니다.</summary>
    void FramesChanged();

    /// <summary>앱의 되돌리기. 할 것이 없으면 false 입니다.</summary>
    bool Undo(bool redo);
}

/// <summary>오래 걸리는 일의 지금 상태.</summary>
public interface IAgentJob
{
    bool IsRunning { get; }

    System.Text.Json.Nodes.JsonNode? Status { get; }
}
