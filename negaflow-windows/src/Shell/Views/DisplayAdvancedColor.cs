using System.Runtime.InteropServices;

namespace Negaflow.Shell.Views;

/// <summary>
/// 화면 하나가 지금 Advanced Color(ACM·WCG·HDR)로 돌고 있는지 묻습니다.
/// </summary>
/// <remarks>
/// 켜져 있으면 Windows 가 앱 화소를 sRGB 로 보고 화면 색으로 옮깁니다. <c>GetICMProfileW</c> 의
/// 대답만으로는 알 수 없습니다 — 프로세스가 처음 받은 프로파일을 계속 돌려주어서, 실행 중에
/// 켜고 끄면 옛 값이 남습니다. 여기 쓰는 <c>DisplayConfigGetDeviceInfo</c> 는 부를 때마다 지금
/// 상태를 읽고, 검증 PC 에서 한 번에 0.01~0.02ms 가 걸렸습니다.
/// </remarks>
internal static class DisplayAdvancedColor
{
    private const uint OnlyActivePaths = 2;
    private const uint GetSourceName = 1;
    private const uint GetAdvancedColorInfo2 = 15;
    private const uint StandardDynamicRange = 0;

    // 연결을 읽는 사이에 모니터가 붙으면 크기가 달라집니다. 몇 번만 다시 묻습니다.
    private const int ErrorInsufficientBuffer = 122;
    private const int MaximumAttempts = 3;

    /// <param name="gdiDeviceName"><c>\\.\DISPLAY1</c> 꼴의 이름입니다.</param>
    /// <returns>켜져 있으면 true, 꺼져 있으면 false, 알 수 없으면 null 입니다.</returns>
    internal static bool? IsActive(string gdiDeviceName)
    {
        foreach (PathInfo path in ActivePaths())
        {
            SourceDeviceName source = new()
            {
                Header = new(GetSourceName, Marshal.SizeOf<SourceDeviceName>(), path.Source.Adapter, path.Source.Id),
            };
            if (DisplayConfigGetDeviceInfo(ref source) != 0 ||
                !string.Equals(source.Name, gdiDeviceName, StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            AdvancedColorInfo2 color = new()
            {
                Header = new(GetAdvancedColorInfo2, Marshal.SizeOf<AdvancedColorInfo2>(), path.Target.Adapter, path.Target.Id),
            };
            return DisplayConfigGetDeviceInfo(ref color) == 0
                ? color.ActiveColorMode != StandardDynamicRange
                : null;
        }
        return null;
    }

    private static PathInfo[] ActivePaths()
    {
        for (int attempt = 0; attempt < MaximumAttempts; ++attempt)
        {
            if (GetDisplayConfigBufferSizes(OnlyActivePaths, out uint pathCount, out uint modeCount) != 0)
            {
                return [];
            }
            PathInfo[] paths = new PathInfo[pathCount];
            ModeInfo[] modes = new ModeInfo[modeCount];
            int status = QueryDisplayConfig(OnlyActivePaths, ref pathCount, paths, ref modeCount, modes, 0);
            if (status == 0)
            {
                return paths.AsSpan(0, (int)Math.Min(pathCount, (uint)paths.Length)).ToArray();
            }
            if (status != ErrorInsufficientBuffer)
            {
                return [];
            }
        }
        return [];
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Luid
    {
        public uint Low;
        public int High;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SourceInfo
    {
        public Luid Adapter;
        public uint Id;
        public uint ModeIndex;
        public uint Status;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct TargetInfo
    {
        public Luid Adapter;
        public uint Id;
        public uint ModeIndex;
        public uint OutputTechnology;
        public uint Rotation;
        public uint Scaling;
        public uint RefreshNumerator;
        public uint RefreshDenominator;
        public uint ScanLineOrdering;
        public int Available;
        public uint Status;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PathInfo
    {
        public SourceInfo Source;
        public TargetInfo Target;
        public uint Flags;
    }

    // 내용은 쓰지 않습니다. QueryDisplayConfig 가 자리를 요구합니다(DISPLAYCONFIG_MODE_INFO).
    [StructLayout(LayoutKind.Sequential, Size = 64)]
    private struct ModeInfo
    {
        public uint Type;
        public uint Id;
        public Luid Adapter;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Header(uint type, int size, Luid adapter, uint id)
    {
        public uint Type = type;
        public uint Size = (uint)size;
        public Luid Adapter = adapter;
        public uint Id = id;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct SourceDeviceName
    {
        public Header Header;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string Name;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct AdvancedColorInfo2
    {
        public Header Header;
        public uint Flags;
        public uint Encoding;
        public uint BitsPerChannel;
        public uint ActiveColorMode;
    }

    [DllImport("user32.dll")]
    private static extern int GetDisplayConfigBufferSizes(uint flags, out uint pathCount, out uint modeCount);

    [DllImport("user32.dll")]
    private static extern int QueryDisplayConfig(
        uint flags,
        ref uint pathCount,
        [Out] PathInfo[] paths,
        ref uint modeCount,
        [Out] ModeInfo[] modes,
        nint topology);

    [DllImport("user32.dll")]
    private static extern int DisplayConfigGetDeviceInfo(ref SourceDeviceName request);

    [DllImport("user32.dll")]
    private static extern int DisplayConfigGetDeviceInfo(ref AdvancedColorInfo2 request);
}
