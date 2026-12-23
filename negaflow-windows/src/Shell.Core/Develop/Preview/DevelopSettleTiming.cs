namespace Negaflow.Shell.Develop;

/// <summary>
/// 마지막 편집 뒤 정착본을 언제 그리기 시작할지 정합니다. macOS <c>DevelopSettleTiming</c> 과 같은
/// 규칙입니다.
/// </summary>
/// <remarks>
/// 정착을 미루는 까닭은 하나입니다 — 이어지는 편집이 곧 올 때 무거운 렌더가 다음 화면을 늦추지 않게
/// 하려는 것입니다. 손을 뗐거나 한 번짜리 조절이면 기다릴 편집이 없으니 바로 정착합니다. 언제나
/// 0.14초를 기다리던 때에는 한 칸 조절의 정착 시간 가운데 그만큼이 대기였습니다.
/// </remarks>
public sealed class DevelopSettleTiming
{
    private TimeSpan? lastEdit;
    private bool isRepeating;
    private bool editedWhilePressed;

    public void NoteEdit(TimeSpan now, bool pointerIsPressed)
    {
        isRepeating = lastEdit is { } last && now - last < DevelopPreviewProxy.SettleWindow * 2;
        editedWhilePressed = pointerIsPressed;
        lastEdit = now;
    }

    /// <summary>더 기다릴 편집이 없는지입니다. 누르고 있는 동안에는 언제든 다음 값이 올 수 있습니다.</summary>
    public bool ExpectsNoMoreEdits(bool pointerIsPressed) =>
        !pointerIsPressed && (editedWhilePressed || !isRepeating);
}
