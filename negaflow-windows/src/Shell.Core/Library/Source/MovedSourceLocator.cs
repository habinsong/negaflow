using Negaflow.Catalog;

namespace Negaflow.Shell;

/// <summary>원본 하나를 확인하는 데 필요한 값입니다. 문서를 건드리지 않고 워커에서 읽습니다.</summary>
internal sealed record SourceProbe(
    string SourcePath,
    string? FileReference,
    string? InfraredPath,
    bool HasDefectRecipe);

/// <param name="Moved">옛 자리에서 사라졌고 새 자리를 찾은 원본입니다.</param>
/// <param name="Companions">원본과 같은 폴더로 함께 옮겨진 IR 입니다.</param>
/// <param name="References">새로 읽은 파일 표식입니다. 적힌 것과 다른 것만 있습니다.</param>
internal sealed record SourceProbeResult(
    IReadOnlyList<SourceRelinkMapping> Moved,
    IReadOnlyList<SourceRelinkMapping> Companions,
    IReadOnlyDictionary<string, string> References);

/// <summary>
/// 가져온 원본이 어디로 갔는지만 봅니다. 폴더에 새로 생긴 파일은 보지 않습니다.
/// macOS <c>prepareLibraryFileSystemRefresh</c> 자리입니다.
/// </summary>
internal static class MovedSourceLocator
{
    internal static IReadOnlyList<SourceProbe> Probes(IReadOnlyList<LibraryFrameSnapshot> frames) =>
        [.. frames
            .GroupBy(frame => frame.SourcePath, StringComparer.OrdinalIgnoreCase)
            .Select(family => new SourceProbe(
                family.Key,
                family.Select(frame => frame.SourceFileReference).FirstOrDefault(value => value is not null),
                family.Select(frame => frame.InfraredPath).FirstOrDefault(value => value is not null),
                family.Any(frame => frame.DefectRecipe is not null)))];

    internal static SourceProbeResult Locate(IReadOnlyList<SourceProbe> probes)
    {
        List<SourceRelinkMapping> moved = [];
        List<SourceRelinkMapping> companions = [];
        Dictionary<string, string> references = new(StringComparer.OrdinalIgnoreCase);
        foreach (SourceProbe probe in probes)
        {
            if (File.Exists(probe.SourcePath))
            {
                if (SourceFileReference.Capture(probe.SourcePath) is { } captured &&
                    captured != probe.FileReference)
                {
                    references[probe.SourcePath] = captured;
                }
                continue;
            }
            if (SourceFileReference.Locate(probe.FileReference, probe.SourcePath) is not { } location ||
                string.Equals(location, probe.SourcePath, StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            moved.Add(new SourceRelinkMapping(probe.SourcePath, location));
            if (probe.InfraredPath is { } infrared && !File.Exists(infrared) &&
                Path.GetDirectoryName(location) is { } folder &&
                Path.Combine(folder, Path.GetFileName(infrared)) is { } companion &&
                File.Exists(companion))
            {
                companions.Add(new SourceRelinkMapping(infrared, companion));
            }
            if (probe.HasDefectRecipe)
            {
                // 재연결은 결함 기록의 원본 지문을 대조합니다. 큰 스캔의 지문을 UI 스레드에서
                // 읽지 않도록 여기서 먼저 읽어 캐시에 넣어 둡니다.
                _ = DefectSourceIdentityReader.TryRead(location, out _);
            }
        }
        return new SourceProbeResult(moved, companions, references);
    }
}
