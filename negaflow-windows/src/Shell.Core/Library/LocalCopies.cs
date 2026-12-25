using System.Security.Cryptography;

namespace Negaflow.Shell.Library;

/// <summary>휴지통이 없는 곳의 파일을 이 컴퓨터로 옮겨 담는 임시 폴더입니다.</summary>
/// <remarks>원래 경로를 폴더 이름으로 살려, 휴지통의 "원래 위치" 에서 어디 있던 파일인지 보이게 합니다.</remarks>
internal sealed class LocalCopies : IDisposable
{
    private readonly string _root = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Negaflow",
        "Recycled",
        Guid.NewGuid().ToString("N")[..8]);

    /// <summary>원본과 내용이 같은 복사본의 경로입니다. 만들지 못하면 없습니다.</summary>
    public string? Add(string path)
    {
        try
        {
            string full = Path.GetFullPath(path);
            string copy = Path.Combine([_root, .. full.Split(['\\', '/', ':', '?'], StringSplitOptions.RemoveEmptyEntries)]);
            Directory.CreateDirectory(Path.GetDirectoryName(copy)!);
            File.Copy(full, copy, overwrite: false);
            return Hash(full).AsSpan().SequenceEqual(Hash(copy)) ? copy : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException
            or NotSupportedException or ArgumentException)
        {
            return null;
        }
    }

    private static byte[] Hash(string path)
    {
        using FileStream stream = File.OpenRead(path);
        return SHA256.HashData(stream);
    }

    public void Dispose()
    {
        try
        {
            if (Directory.Exists(_root))
            {
                Directory.Delete(_root, recursive: true);
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // 남은 것은 복사본뿐입니다.
        }
    }
}
