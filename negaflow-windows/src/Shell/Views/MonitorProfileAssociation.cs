using System.Runtime.InteropServices;

namespace Negaflow.Shell.Views;

/// <summary>
/// Windows 색 관리(WCS)에 이 모니터의 기본 프로파일로 등록된 ICC 를 찾습니다.
/// </summary>
/// <remarks>
/// <c>GetICMProfileW</c> 는 프로세스가 처음 받은 값을 계속 돌려줍니다. WCS 조회는 부를 때마다
/// 등록된 값을 새로 읽으므로 실행 중에 바꾼 프로파일이 보입니다. Advanced Color 가 꺼진
/// 화면에서만 씁니다.
/// </remarks>
internal static class MonitorProfileAssociation
{
    private const uint DisplayDeviceActive = 1;
    private const uint MonitorClass = 0x6D6E7472; // 'mntr'
    private const int SystemWide = 0;
    private const int CurrentUser = 1;
    private const int ProfileTypeIcc = 0;
    private const int ProfileSubtypeNone = 4;
    private const int ErrorFileNotFound = 2;
    private const uint MaximumNameBytes = 4096;

    /// <summary>등록된 프로파일의 전체 경로를 찾습니다.</summary>
    /// <param name="path">등록된 것이 없으면 null 입니다.</param>
    /// <returns>조회 자체가 실패하면 false 입니다. "등록된 것이 없음"은 true 입니다.</returns>
    internal static bool TryFind(string gdiDeviceName, out string? path)
    {
        path = null;
        if (MonitorDeviceId(gdiDeviceName) is not { } monitor)
        {
            return false;
        }
        // 사용자가 "이 장치에 내 설정 사용"을 켰을 때만 사용자 목록이 시스템 목록을 덮습니다.
        int scope = WcsGetUsePerUserProfiles(monitor, MonitorClass, out bool perUser) && perUser
            ? CurrentUser
            : SystemWide;
        if (!WcsGetDefaultColorProfileSize(
                scope, monitor, ProfileTypeIcc, ProfileSubtypeNone, 0, out uint bytes))
        {
            return Marshal.GetLastPInvokeError() == ErrorFileNotFound;
        }
        if (bytes is < 2 or > MaximumNameBytes)
        {
            return false;
        }
        char[] name = new char[(bytes / sizeof(char)) + 1];
        if (!WcsGetDefaultColorProfile(
                scope, monitor, ProfileTypeIcc, ProfileSubtypeNone, 0, bytes, name))
        {
            return Marshal.GetLastPInvokeError() == ErrorFileNotFound;
        }
        string file = Text(name);
        if (file.Length == 0)
        {
            return false;
        }
        // 이름만 돌려줍니다. 프로파일은 시스템 색 폴더에 있습니다.
        if (!Path.IsPathFullyQualified(file))
        {
            if (ColorDirectory() is not { } directory)
            {
                return false;
            }
            file = Path.Combine(directory, file);
        }
        path = file;
        return true;
    }

    private static string? MonitorDeviceId(string gdiDeviceName)
    {
        string? first = null;
        for (uint index = 0; ; ++index)
        {
            DisplayDevice device = new() { Size = Marshal.SizeOf<DisplayDevice>() };
            if (!EnumDisplayDevices(gdiDeviceName, index, ref device, 0))
            {
                return first;
            }
            if (string.IsNullOrEmpty(device.DeviceId))
            {
                continue;
            }
            if ((device.State & DisplayDeviceActive) != 0)
            {
                return device.DeviceId;
            }
            first ??= device.DeviceId;
        }
    }

    private static string? ColorDirectory()
    {
        char[] buffer = new char[520];
        uint bytes = (uint)(buffer.Length * sizeof(char));
        return GetColorDirectory(null, buffer, ref bytes) && Text(buffer) is { Length: > 0 } directory
            ? directory
            : null;
    }

    private static string Text(char[] buffer)
    {
        int end = Array.IndexOf(buffer, '\0');
        return new string(buffer, 0, end < 0 ? buffer.Length : end);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DisplayDevice
    {
        public int Size;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string DeviceName;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceString;

        public uint State;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceId;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceKey;
    }

    [DllImport("user32.dll", EntryPoint = "EnumDisplayDevicesW", CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool EnumDisplayDevices(
        string device,
        uint index,
        ref DisplayDevice result,
        uint flags);

    [DllImport("mscms.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool WcsGetUsePerUserProfiles(
        string device,
        uint deviceClass,
        [MarshalAs(UnmanagedType.Bool)] out bool perUser);

    [DllImport("mscms.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool WcsGetDefaultColorProfileSize(
        int scope,
        string device,
        int profileType,
        int profileSubtype,
        uint profileId,
        out uint bytes);

    [DllImport("mscms.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool WcsGetDefaultColorProfile(
        int scope,
        string device,
        int profileType,
        int profileSubtype,
        uint profileId,
        uint bytes,
        [Out] char[] name);

    [DllImport("mscms.dll", EntryPoint = "GetColorDirectoryW", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetColorDirectory(string? machine, [Out] char[] buffer, ref uint bytes);
}
