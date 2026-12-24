using System.Security.Cryptography;

namespace Negaflow.Shell.Agent;

/// <summary>내용이 똑같은 파일을 찾습니다. 크기가 같은 것끼리만 내용을 읽습니다.</summary>
internal static class AgentDuplicates
{
    private const int BufferBytes = 1 << 20;

    public static List<(long Bytes, string[] Paths)> Find(IEnumerable<string> paths, CancellationToken cancellationToken)
    {
        List<(long, string[])> groups = [];
        IEnumerable<IGrouping<long, FileInfo>> bySize = paths
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .Select(path => new FileInfo(path))
            .Where(file => file.Exists)
            .GroupBy(file => file.Length)
            .Where(group => group.Skip(1).Any());
        foreach (IGrouping<long, FileInfo> candidates in bySize)
        {
            Dictionary<string, List<string>> byContent = new(StringComparer.Ordinal);
            foreach (FileInfo file in candidates)
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (Digest(file.FullName) is not { } digest)
                {
                    continue;
                }
                if (!byContent.TryGetValue(digest, out List<string>? same))
                {
                    byContent[digest] = same = [];
                }
                same.Add(file.FullName);
            }
            groups.AddRange(byContent.Values.Where(same => same.Count > 1).Select(same => (candidates.Key, same.ToArray())));
        }
        return groups;
    }

    private static string? Digest(string path)
    {
        try
        {
            using FileStream stream = new(
                path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, BufferBytes,
                FileOptions.SequentialScan);
            return Convert.ToHexString(SHA256.HashData(stream));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }
}
