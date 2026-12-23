using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Negaflow.Shell.Library;

/// <summary>
/// 크기·시각·식별값만 볼 때 쓰는 핸들입니다. 내용을 읽겠다고 열면 실시간 백신이 그 자리에서
/// 파일을 검사합니다 — 실측 45MB 스캔 첫 열기 3~6ms, 속성만 열면 0.07ms 였고 사진을 고르는
/// 화면 스레드가 그만큼 멈췄습니다. 공유 모드와도 부딪치지 않습니다.
/// </summary>
internal static class FileAttributeHandle
{
    private const uint FileReadAttributes = 0x80;
    private const uint FileShareAll = 0x7;
    private const uint OpenExisting = 3;
    private const int MaxShortPath = 260;

    /// <summary>못 열면 <see cref="SafeHandle.IsInvalid"/> 인 핸들입니다.</summary>
    internal static SafeFileHandle Open(string path) =>
        CreateFile(
            Extended(Path.GetFullPath(path)), FileReadAttributes, FileShareAll, nint.Zero, OpenExisting,
            flags: 0, nint.Zero);

    // .NET 의 파일 API 가 긴 경로에 하는 일과 같습니다.
    private static string Extended(string path) =>
        path.Length < MaxShortPath || path.StartsWith(@"\\?\", StringComparison.Ordinal)
            ? path
            : path.StartsWith(@"\\", StringComparison.Ordinal)
                ? @"\\?\UNC\" + path[2..]
                : @"\\?\" + path;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "CreateFileW")]
    private static extern SafeFileHandle CreateFile(
        string name, uint access, uint share, nint security, uint disposition, uint flags, nint template);
}
