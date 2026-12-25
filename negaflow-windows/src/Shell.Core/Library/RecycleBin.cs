using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Negaflow.Shell.Library;

/// <summary>파일을 OS 휴지통으로 옮기고, 휴지통 안의 자리를 돌려줍니다.</summary>
internal static class RecycleBin
{
    private const uint Silent = 0x0004;
    private const uint NoConfirmation = 0x0010;
    private const uint NoConfirmMkdir = 0x0200;
    private const uint NoErrorUi = 0x0400;
    private const uint RecycleOnDelete = 0x0008_0000;
    private const uint AddUndoRecord = 0x2000_0000;
    private const uint FileSystemPath = 0x8005_8000;
    private const uint RecycleIfPossible = 0x80;
    private const int Abort = unchecked((int)0x8000_4004);
    private const uint DriveFixed = 3;
    private const string VolumeSettings =
        @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\BitBucket\Volume\";

    /// <summary>휴지통이 있는 드라이브인지 봅니다. 네트워크와 이동식 드라이브에는 없습니다.</summary>
    public static bool Covers(string path)
    {
        char[] mount = new char[Math.Max(path.Length + 1, 260)];
        return OperatingSystem.IsWindows() && GetVolumePathNameW(path, mount, (uint)mount.Length) &&
            GetDriveTypeW(Text(mount)) == DriveFixed;
    }

    /// <summary>휴지통보다 큰 파일은 셸이 묻지 않고 바로 지웁니다.</summary>
    public static bool Fits(string path) =>
        Capacity(path) is { } capacity && new FileInfo(path).Length <= capacity;

    /// <summary>옮긴 것만 돌려줍니다. 하나라도 거절되면 거기서 멈춥니다.</summary>
    public static IReadOnlyList<SourceTrashMove> Move(IReadOnlyList<string> paths)
    {
        Sink sink = new();
        Thread worker = new(() => Run(paths, sink)) { IsBackground = true };
        if (OperatingSystem.IsWindows())
        {
            worker.SetApartmentState(ApartmentState.STA);
        }
        worker.Start();
        worker.Join();
        return sink.Moved;
    }

    public static void Restore(SourceTrashMove move)
    {
        File.Move(move.TrashedPath, move.OriginalPath, overwrite: false);
        Forget(move);
    }

    /// <summary>휴지통에서 그 한 건만 비웁니다.</summary>
    public static void Discard(SourceTrashMove move)
    {
        File.Delete(move.TrashedPath);
        Forget(move);
    }

    private static void Forget(SourceTrashMove move)
    {
        string name = Path.GetFileName(move.TrashedPath);
        if (name.StartsWith("$R", StringComparison.OrdinalIgnoreCase))
        {
            File.Delete(Path.Combine(Path.GetDirectoryName(move.TrashedPath)!, "$I" + name[2..]));
        }
    }

    private static void Run(IReadOnlyList<string> paths, Sink sink)
    {
        try
        {
            IFileOperation operation = (IFileOperation)new FileOperation();
            operation.SetOperationFlags(
                Silent | NoConfirmation | NoConfirmMkdir | NoErrorUi | RecycleOnDelete | AddUndoRecord);
            foreach (string path in paths)
            {
                operation.DeleteItem(SHCreateItemFromParsingName(path, 0, typeof(IShellItem).GUID), sink);
            }
            operation.PerformOperations();
        }
        catch (Exception error) when (error is COMException or IOException or UnauthorizedAccessException
            or InvalidCastException or ArgumentException)
        {
            // 옮겨진 것은 sink 가 알고 있습니다.
        }
    }

    private static long? Capacity(string path)
    {
        char[] mount = new char[Math.Max(path.Length + 1, 260)];
        char[] volume = new char[64];
        if (!OperatingSystem.IsWindows() ||
            !GetVolumePathNameW(path, mount, (uint)mount.Length) ||
            !GetVolumeNameForVolumeMountPointW(Text(mount), volume, (uint)volume.Length))
        {
            return null;
        }
        string name = Text(volume);
        string id = name[name.IndexOf('{')..(name.IndexOf('}') + 1)];
        const long Megabyte = 1L << 20;
        if (Registry.GetValue(VolumeSettings + id, "MaxCapacity", null) is int megabytes)
        {
            return megabytes * Megabyte;
        }
        // 정해 둔 값이 없으면 Windows 기본값: 40GB 까지 10%, 그 위로 5%.
        const long First = 40L << 30;
        long total = new DriveInfo(Text(mount)).TotalSize;
        return Math.Min(total, First) / 10 + Math.Max(0, total - First) / 20;
    }

    private static string Text(char[] buffer) => new(buffer, 0, Array.IndexOf(buffer, '\0'));

    [ClassInterface(ClassInterfaceType.None)]
    private sealed class Sink : IFileOperationProgressSink
    {
        public List<SourceTrashMove> Moved { get; } = [];

        public int PreDeleteItem(uint flags, IShellItem item) =>
            (flags & RecycleIfPossible) != 0 ? 0 : Abort;

        public int PostDeleteItem(uint flags, IShellItem item, int result, IShellItem? recycled)
        {
            if (result < 0 || recycled is null)
            {
                return Abort;
            }
            Moved.Add(new SourceTrashMove(
                item.GetDisplayName(FileSystemPath), recycled.GetDisplayName(FileSystemPath)));
            return 0;
        }

        public int StartOperations() => 0;
        public int FinishOperations(int result) => 0;
        public int PreRenameItem(uint flags, nint item, nint name) => 0;
        public int PostRenameItem(uint flags, nint item, nint name, int result, nint created) => 0;
        public int PreMoveItem(uint flags, nint item, nint folder, nint name) => 0;
        public int PostMoveItem(uint flags, nint item, nint folder, nint name, int result, nint created) => 0;
        public int PreCopyItem(uint flags, nint item, nint folder, nint name) => 0;
        public int PostCopyItem(uint flags, nint item, nint folder, nint name, int result, nint created) => 0;
        public int PreNewItem(uint flags, nint folder, nint name) => 0;
        public int PostNewItem(uint flags, nint folder, nint name, nint template, uint attributes, int result, nint created) => 0;
        public int UpdateProgress(uint total, uint done) => 0;
        public int ResetTimer() => 0;
        public int PauseTimer() => 0;
        public int ResumeTimer() => 0;
    }

    [ComImport, Guid("3ad05575-8857-4850-9277-11b85bdb8e09")]
    private class FileOperation;

    [ComImport, Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem
    {
        void BindToHandler();
        void GetParent();
        [return: MarshalAs(UnmanagedType.LPWStr)]
        string GetDisplayName(uint form);
    }

    [ComImport, Guid("947aab5f-0a5c-4c13-b4d6-4bf7836fc9f8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IFileOperation
    {
        void Advise();
        void Unadvise();
        void SetOperationFlags(uint flags);
        void SetProgressMessage();
        void SetProgressDialog();
        void SetProperties();
        void SetOwnerWindow();
        void ApplyPropertiesToItem();
        void ApplyPropertiesToItems();
        void RenameItem();
        void RenameItems();
        void MoveItem();
        void MoveItems();
        void CopyItem();
        void CopyItems();
        void DeleteItem(IShellItem item, IFileOperationProgressSink sink);
        void DeleteItems();
        void NewItem();
        void PerformOperations();
    }

    [ComImport, Guid("04b0f1a7-9490-44bc-96e1-4296a31252e2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IFileOperationProgressSink
    {
        [PreserveSig] int StartOperations();
        [PreserveSig] int FinishOperations(int result);
        [PreserveSig] int PreRenameItem(uint flags, nint item, nint name);
        [PreserveSig] int PostRenameItem(uint flags, nint item, nint name, int result, nint created);
        [PreserveSig] int PreMoveItem(uint flags, nint item, nint folder, nint name);
        [PreserveSig] int PostMoveItem(uint flags, nint item, nint folder, nint name, int result, nint created);
        [PreserveSig] int PreCopyItem(uint flags, nint item, nint folder, nint name);
        [PreserveSig] int PostCopyItem(uint flags, nint item, nint folder, nint name, int result, nint created);
        [PreserveSig] int PreDeleteItem(uint flags, IShellItem item);
        [PreserveSig] int PostDeleteItem(uint flags, IShellItem item, int result, IShellItem? recycled);
        [PreserveSig] int PreNewItem(uint flags, nint folder, nint name);
        [PreserveSig] int PostNewItem(uint flags, nint folder, nint name, nint template, uint attributes, int result, nint created);
        [PreserveSig] int UpdateProgress(uint total, uint done);
        [PreserveSig] int ResetTimer();
        [PreserveSig] int PauseTimer();
        [PreserveSig] int ResumeTimer();
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    private static extern IShellItem SHCreateItemFromParsingName(
        string path, nint context, [MarshalAs(UnmanagedType.LPStruct)] Guid type);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern uint GetDriveTypeW(string root);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetVolumePathNameW(string path, [Out] char[] mount, uint length);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetVolumeNameForVolumeMountPointW(string mount, [Out] char[] volume, uint length);
}
