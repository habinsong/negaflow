using System.Runtime.InteropServices;

namespace Negaflow.Shell.Services;

/// <summary>마우스 단추가 지금 눌려 있는지입니다. macOS <c>NSEvent.pressedMouseButtons</c> 자리입니다.</summary>
internal static class PointerButtonState
{
    private const int LeftButton = 0x01;
    private const int RightButton = 0x02;
    private const int SwappedButtons = 23;

    /// <summary>좌우를 바꿔 쓰는 설정에서도 주 단추를 봅니다. 값은 물리 단추 기준으로 옵니다.</summary>
    internal static bool IsPrimaryPressed() =>
        GetAsyncKeyState(GetSystemMetrics(SwappedButtons) != 0 ? RightButton : LeftButton) < 0;

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int virtualKey);

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int index);
}
