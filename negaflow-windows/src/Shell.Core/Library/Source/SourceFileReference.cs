using System.Globalization;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Negaflow.Shell;

/// <summary>
/// 경로가 바뀌어도 같은 파일을 다시 찾는 표식입니다. macOS <c>SourceBookmark</c> 자리로, NTFS 는
/// 파일이 지워질 때까지 같은 파일 ID 를 지킵니다. 볼륨 일련번호와 함께 적어 드라이브 문자가
/// 바뀐 외장 디스크도 찾고, 다른 디스크의 같은 번호는 가려냅니다.
/// </summary>
internal static class SourceFileReference
{
    private const string RecycleBinSegment = @"\$RECYCLE.BIN\";

    internal static string? Capture(string path)
    {
        try
        {
            using SafeFileHandle handle = File.OpenHandle(
                path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            return TryReadId(handle, out FileIdInformation id)
                ? string.Create(
                    CultureInfo.InvariantCulture,
                    $"{id.VolumeSerialNumber:x16}:{id.High:x16}{id.Low:x16}")
                : null;
        }
        catch (Exception error) when (IsFileError(error))
        {
            return null;
        }
    }

    /// <summary>
    /// 표식이 가리키는 파일의 지금 경로입니다. 볼륨이 떠 있지 않거나, 파일이 지워졌거나,
    /// 휴지통에 있으면 없습니다.
    /// </summary>
    internal static string? Locate(string? reference, string lastKnownPath)
    {
        if (!TryParse(reference, out FileIdInformation id))
        {
            return null;
        }
        try
        {
            using SafeFileHandle? volume = OpenVolume(id.VolumeSerialNumber, lastKnownPath);
            if (volume is null)
            {
                return null;
            }
            FileIdDescriptor descriptor = new()
            {
                Size = (uint)Marshal.SizeOf<FileIdDescriptor>(),
                Type = ExtendedFileIdType,
                Low = id.Low,
                High = id.High,
            };
            using SafeFileHandle file = OpenFileById(
                volume, ref descriptor, FileReadAttributes, FileShareAll, nint.Zero, 0);
            if (file.IsInvalid || FinalPath(file) is not { } path ||
                path.Contains(RecycleBinSegment, StringComparison.OrdinalIgnoreCase) ||
                !File.Exists(path))
            {
                return null;
            }
            return path;
        }
        catch (Exception error) when (IsFileError(error))
        {
            return null;
        }
    }

    private static SafeFileHandle? OpenVolume(ulong serial, string lastKnownPath)
    {
        string? lastRoot = Path.GetPathRoot(lastKnownPath);
        if (lastRoot is not null && TryOpenRoot(lastRoot, serial) is { } known)
        {
            return known;
        }
        foreach (DriveInfo drive in DriveInfo.GetDrives())
        {
            if (drive.DriveType is DriveType.Fixed or DriveType.Removable &&
                !string.Equals(drive.Name, lastRoot, StringComparison.OrdinalIgnoreCase) &&
                TryOpenRoot(drive.Name, serial) is { } moved)
            {
                return moved;
            }
        }
        return null;
    }

    private static SafeFileHandle? TryOpenRoot(string root, ulong serial)
    {
        SafeFileHandle handle = CreateFile(
            root, FileReadAttributes, FileShareAll, nint.Zero, OpenExisting,
            FileFlagBackupSemantics, nint.Zero);
        if (!handle.IsInvalid && TryReadId(handle, out FileIdInformation id) &&
            id.VolumeSerialNumber == serial)
        {
            return handle;
        }
        handle.Dispose();
        return null;
    }

    private static bool TryReadId(SafeFileHandle handle, out FileIdInformation id) =>
        GetFileInformationByHandleEx(
            handle, FileIdInfoClass, out id, (uint)Marshal.SizeOf<FileIdInformation>()) &&
        (id.Low != 0UL || id.High != 0UL);

    private static string? FinalPath(SafeFileHandle handle)
    {
        char[] buffer = new char[1024];
        uint length = GetFinalPathNameByHandle(handle, buffer, (uint)buffer.Length, 0);
        if (length > buffer.Length)
        {
            buffer = new char[length];
            length = GetFinalPathNameByHandle(handle, buffer, (uint)buffer.Length, 0);
        }
        if (length == 0 || length > buffer.Length)
        {
            return null;
        }
        string path = new(buffer, 0, (int)length);
        if (path.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase))
        {
            return @"\\" + path[8..];
        }
        return path.StartsWith(@"\\?\", StringComparison.Ordinal) ? path[4..] : path;
    }

    private static bool TryParse(string? reference, out FileIdInformation id)
    {
        id = default;
        if (reference is not { Length: 49 } || reference[16] != ':' ||
            !TryHex(reference.AsSpan(0, 16), out ulong serial) ||
            !TryHex(reference.AsSpan(17, 16), out ulong high) ||
            !TryHex(reference.AsSpan(33, 16), out ulong low))
        {
            return false;
        }
        id = new FileIdInformation { VolumeSerialNumber = serial, Low = low, High = high };
        return true;
    }

    private static bool TryHex(ReadOnlySpan<char> text, out ulong value) =>
        ulong.TryParse(text, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out value);

    private static bool IsFileError(Exception error) =>
        error is IOException or UnauthorizedAccessException or NotSupportedException or
            ArgumentException;

    private const uint FileReadAttributes = 0x80;
    private const uint FileShareAll = 0x7;
    private const uint OpenExisting = 3;
    private const uint FileFlagBackupSemantics = 0x02000000;
    private const uint ExtendedFileIdType = 2;
    private const int FileIdInfoClass = 18;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "CreateFileW")]
    private static extern SafeFileHandle CreateFile(
        string name, uint access, uint share, nint security, uint disposition, uint flags, nint template);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern SafeFileHandle OpenFileById(
        SafeFileHandle volumeHint, ref FileIdDescriptor id, uint access, uint share, nint security, uint flags);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandleEx(
        SafeFileHandle file, int informationClass, out FileIdInformation information, uint size);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "GetFinalPathNameByHandleW")]
    private static extern uint GetFinalPathNameByHandle(
        SafeFileHandle file, [Out] char[] path, uint length, uint flags);

    [StructLayout(LayoutKind.Sequential)]
    private struct FileIdInformation
    {
        internal ulong VolumeSerialNumber;
        internal ulong Low;
        internal ulong High;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FileIdDescriptor
    {
        internal uint Size;
        internal uint Type;
        internal ulong Low;
        internal ulong High;
    }
}
