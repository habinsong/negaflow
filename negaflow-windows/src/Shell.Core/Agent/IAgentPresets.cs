using Negaflow.Catalog;

namespace Negaflow.Shell.Agent;

/// <summary>사용자 현상 프리셋. 현상 화면이 들고 있는 목록을 함께 씁니다.</summary>
public interface IAgentPresets
{
    IReadOnlyList<DevelopUserPreset> All { get; }

    DevelopUserPreset? Save(LibraryFrameSnapshot photo, string name);

    bool Delete(Guid id);

    /// <summary>이름 없이 저장한 스냅샷에 붙일 이름. 화면의 버전 저장과 같습니다.</summary>
    string NextSnapshotName(LibraryFrameSnapshot photo);
}
