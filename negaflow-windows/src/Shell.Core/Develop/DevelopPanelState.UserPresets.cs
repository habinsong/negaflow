using Negaflow.Catalog;

namespace Negaflow.Shell;

public sealed partial class DevelopPanelState
{
    /// <summary>고른 사진이 아닌 사진의 설정으로 사용자 프리셋을 만듭니다.</summary>
    public DevelopUserPreset? SaveUserPreset(LibraryFrameSnapshot frame, string name) =>
        versionPresets.SaveUserPreset(frame, name);
}
