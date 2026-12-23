using System.Runtime.InteropServices;
using System.Text;

namespace Negaflow.Shell.Views;

/// <summary>
/// 지금 창이 놓인 화면의 색 프로파일 이름입니다.
/// </summary>
/// <remarks>
/// macOS 는 <c>NSScreen.main?.colorSpace?.localizedName</c> 을 냅니다
/// (<c>ColorManagementSettingsSection.swift:114-117</c>). Windows 에는 그와 같은
/// "색 공간의 이름" API 가 없습니다. 그래서 화면에 걸린 ICC 프로파일의 파일 이름(확장자
/// 제외)을 씁니다 — 지어낸 값이 아니라 시스템이 실제로 쓰는 프로파일입니다.
/// 못 읽으면 macOS 와 같은 자리에 대체 문구를 냅니다.
/// </remarks>
internal static class MonitorColorProfile
{
    private const uint MonitorDefaultToPrimary = 1;
    private const uint StandardRgb = 0x73524742; // 'sRGB' (LCS_sRGB)

    /// <summary>
    /// 프로파일 이름입니다. 걸린 것이 없거나 Windows 가 색을 관리하면 앱이 목표로 삼는 sRGB 의
    /// 이름입니다. 못 읽으면 null 입니다.
    /// </summary>
    internal static string? Name(nint windowHandle)
    {
        if (DeviceName(windowHandle) is not { } device)
        {
            return null;
        }
        string? file = ConversionTarget(device) ?? StandardRgbPath();
        return file is null ? null : System.IO.Path.GetFileNameWithoutExtension(file);
    }

    /// <summary>창이 놓인 모니터입니다. 화면 색관리가 모니터가 바뀌었는지 볼 때 씁니다.</summary>
    internal static nint Monitor(nint windowHandle) =>
        MonitorFromWindow(windowHandle, MonitorDefaultToPrimary);

    /// <summary>
    /// 앱이 sRGB 화소를 옮겨 그려야 할 모니터 ICC 의 전체 경로입니다. 옮기지 않아야 하면 null
    /// 입니다 — 걸린 프로파일이 없거나, Advanced Color(ACM·HDR)가 켜져 Windows 가 옮깁니다.
    /// </summary>
    internal static string? ConversionTarget(nint windowHandle) =>
        DeviceName(windowHandle) is { } device ? ConversionTarget(device) : null;

    private static string? ConversionTarget(string device)
    {
        bool? managed = DisplayAdvancedColor.IsActive(device);
        if (managed == true)
        {
            // Windows 는 앱 화소를 sRGB 로 보고 옮깁니다. HDR 보정 앱이 만든 Advanced Color 용
            // ICC 가 걸려 있어도 마찬가지라, 여기서 그 ICC 로 옮기면 두 번 옮긴 색이 됩니다.
            return null;
        }
        if (managed == false && MonitorProfileAssociation.TryFind(device, out string? assigned))
        {
            return assigned;
        }
        // 상태나 연결을 읽지 못한 화면(원격·가상 화면 등)입니다. 프로세스가 처음 받은 값이라
        // 실행 중 전환은 따라가지 못합니다.
        return CachedPath(device);
    }

    private static string? DeviceName(nint windowHandle)
    {
        nint monitor = MonitorFromWindow(windowHandle, MonitorDefaultToPrimary);
        MonitorInfoEx info = new() { Size = Marshal.SizeOf<MonitorInfoEx>() };
        return monitor != 0 && GetMonitorInfo(monitor, ref info) ? info.DeviceName : null;
    }

    private static string? StandardRgbPath()
    {
        char[] buffer = new char[520];
        uint bytes = (uint)(buffer.Length * sizeof(char));
        if (!GetStandardColorSpaceProfile(null, StandardRgb, buffer, ref bytes))
        {
            return null;
        }
        int end = Array.IndexOf(buffer, '\0');
        string file = new(buffer, 0, end < 0 ? buffer.Length : end);
        return string.IsNullOrWhiteSpace(file) ? null : file;
    }

    private static string? CachedPath(string device)
    {
        nint deviceContext = CreateDC(null, device, null, 0);
        if (deviceContext == 0)
        {
            return null;
        }

        try
        {
            uint length = 0;
            // 첫 호출은 길이만 받습니다. 성공을 돌려주지 않는 것이 정상입니다.
            _ = GetICMProfile(deviceContext, ref length, null);
            if (length == 0 || length > 4096)
            {
                return null;
            }
            StringBuilder path = new((int)length);
            if (!GetICMProfile(deviceContext, ref length, path))
            {
                return null;
            }
            string file = path.ToString();
            return string.IsNullOrWhiteSpace(file) ? null : file;
        }
        finally
        {
            _ = DeleteDC(deviceContext);
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct MonitorInfoEx
    {
        public int Size;
        public Rect Monitor;
        public Rect Work;
        public uint Flags;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string DeviceName;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [DllImport("user32.dll")]
    private static extern nint MonitorFromWindow(nint window, uint flags);

    [DllImport("user32.dll", EntryPoint = "GetMonitorInfoW", CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetMonitorInfo(nint monitor, ref MonitorInfoEx info);

    [DllImport("gdi32.dll", EntryPoint = "CreateDCW", CharSet = CharSet.Unicode)]
    private static extern nint CreateDC(
        string? driver,
        string device,
        string? output,
        nint initializationData);

    [DllImport("gdi32.dll", EntryPoint = "GetICMProfileW", CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetICMProfile(
        nint deviceContext,
        ref uint bufferLength,
        StringBuilder? buffer);

    [DllImport("gdi32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DeleteDC(nint deviceContext);

    [DllImport("mscms.dll", EntryPoint = "GetStandardColorSpaceProfileW", CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetStandardColorSpaceProfile(
        string? machine,
        uint colorSpace,
        [Out] char[] buffer,
        ref uint bytes);
}
