using System.Globalization;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent;

/// <summary>
/// 사진을 짧은 이름으로 부릅니다. UUID 전체는 스무 토큰이 넘어, 목록이 길면 그것만으로 문맥을 먹습니다.
/// </summary>
public sealed class AgentPhotoIndex(LibraryHostService library, IAgentWorkspace workspace)
{
    public const int ReferenceLength = 8;
    private const int MinimumPrefix = 6;

    public LibraryHostService Library { get; } = library;

    /// <summary>맥과 달리 id 가 UUID 가 아닐 수도 있어 앞 여덟 글자가 모자라면 전부 씁니다.</summary>
    public static string Reference(string id)
    {
        ArgumentNullException.ThrowIfNull(id);
        string lower = id.ToLowerInvariant();
        return Guid.TryParse(id, out _) ? lower[..ReferenceLength] : lower;
    }

    public IReadOnlyList<LibraryFrameSnapshot> Resolve(AgentArguments arguments, string key = "photos")
    {
        IReadOnlyList<string> names = arguments.Strings(key);
        return names.Count == 0
            ? throw new AgentToolException($"{key} is required")
            : Resolve(names);
    }

    public LibraryFrameSnapshot One(AgentArguments arguments, string key = "photo")
    {
        List<string> names = [.. arguments.Strings(key)];
        if (key == "photo")
        {
            names.AddRange(arguments.Strings("photos"));
        }
        if (names.Count == 0)
        {
            throw new AgentToolException($"{key} is required");
        }
        IReadOnlyList<LibraryFrameSnapshot> photos = Resolve(names);
        return photos.Count == 1 ? photos[0] : throw new AgentToolException($"{key} must be exactly one photo");
    }

    /// <summary>
    /// 사진 이름, <c>selected</c>, <c>all</c>, <c>shown</c>, <c>shown:&lt;자리&gt;</c>, <c>folder:&lt;경로&gt;</c>, <c>collection:&lt;이름&gt;</c>,
    /// <c>roll:&lt;이름&gt;</c> 을 섞어 받습니다.
    /// </summary>
    public IReadOnlyList<LibraryFrameSnapshot> Resolve(IReadOnlyList<string> names)
    {
        HashSet<string> seen = new(StringComparer.Ordinal);
        List<LibraryFrameSnapshot> result = [];
        foreach (string name in names)
        {
            result.AddRange(Expand(name).Where(photo => seen.Add(photo.Id)));
        }
        return result.Count == 0
            ? throw new AgentToolException($"no photos match {string.Join(", ", names)}")
            : result;
    }

    private IEnumerable<LibraryFrameSnapshot> Expand(string name)
    {
        switch (name)
        {
            case "selected":
                return Selected;
            case "all":
                return Library.Frames.Where(frame => !frame.IsPreviewScan);
            case "shown":
                return Shown;
        }
        if (After(name, "shown:") is { } places)
        {
            return ShownAt(places);
        }
        if (After(name, "folder:") is { } folder)
        {
            return InFolder(folder);
        }
        if (After(name, "collection:") is { } collection)
        {
            return InCollection(collection);
        }
        if (After(name, "roll:") is { } roll)
        {
            return Ordered(Roll(roll).FrameIds);
        }
        if (Library.Frames.FirstOrDefault(frame => string.Equals(frame.Id, name, StringComparison.OrdinalIgnoreCase))
            is { } exact)
        {
            return [exact];
        }
        LibraryFrameSnapshot[] matches = name.Length < MinimumPrefix
            ? []
            : [.. Library.Frames.Where(frame => frame.Id.StartsWith(name, StringComparison.OrdinalIgnoreCase)).Take(2)];
        return matches.Length switch
        {
            1 => matches,
            0 => throw new AgentToolException($"unknown photo {name}"),
            _ => throw new AgentToolException($"photo {name} is ambiguous; use the full id {matches[0].Id}"),
        };
    }

    /// <summary>화면에 보이는 차례의 사진.</summary>
    public IReadOnlyList<LibraryFrameSnapshot> Shown
    {
        get
        {
            LibraryFrameSnapshot[] shown = [.. Ordered(workspace.Shown).Where(frame => !frame.IsPreviewScan)];
            return shown.Length > 0 ? shown : [.. Library.Frames.Where(frame => !frame.IsPreviewScan)];
        }
    }

    /// <summary><c>2</c> 는 두 번째, <c>1..3</c> 은 앞의 세 장, <c>-1</c> 은 마지막 사진입니다.</summary>
    private IEnumerable<LibraryFrameSnapshot> ShownAt(string places)
    {
        int[] ends =
        [
            .. places.Split("..").Select(text =>
                int.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out int place) ? place : 0),
        ];
        if (ends.Length > 2 || ends.Contains(0))
        {
            throw new AgentToolException($"unknown place {places}; write shown:2, shown:1..3 or shown:-1");
        }
        IReadOnlyList<LibraryFrameSnapshot> shown = Shown;
        int first = Math.Max(1, ends[0] < 0 ? shown.Count + ends[0] + 1 : ends[0]);
        int last = Math.Min(shown.Count, ends[^1] < 0 ? shown.Count + ends[^1] + 1 : ends[^1]);
        return first <= last
            ? shown.Take(new Range(first - 1, last))
            : throw new AgentToolException($"no photo at place {places}; {shown.Count} are shown");
    }

    private static string? After(string name, string prefix) =>
        name.StartsWith(prefix, StringComparison.Ordinal) ? name[prefix.Length..] : null;

    public bool IsAvailable(LibraryFrameSnapshot photo) => IsAvailable(Library, photo);

    /// <summary>원본 파일이 제자리에 있는지.</summary>
    public static bool IsAvailable(LibraryHostService library, LibraryFrameSnapshot photo) =>
        library.SourceAvailabilityByFrameId.GetValueOrDefault(photo.Id) != LibrarySourceAvailability.Offline;

    /// <summary>지금 화면에서 고른 사진. 미리보기 스캔은 보정·내보내기 대상이 아닙니다.</summary>
    public IReadOnlyList<LibraryFrameSnapshot> Selected
    {
        get
        {
            IReadOnlyList<LibraryFrameSnapshot> selected = Library.SelectedFrames;
            if (selected.Count == 0 && Library.ActiveFrameId is { } active)
            {
                selected = [.. Library.Frames.Where(frame => frame.Id == active)];
            }
            return [.. selected.Where(frame => !frame.IsPreviewScan)];
        }
    }

    public IReadOnlyList<LibraryFrameSnapshot> InFolder(string path)
    {
        string root = AgentPaths.Full(path);
        string prefix = Path.EndsInDirectorySeparator(root) ? root : root + Path.DirectorySeparatorChar;
        return [.. Library.Frames.Where(frame =>
            !frame.IsPreviewScan && FolderOf(frame) is { Length: > 0 } folder &&
            (string.Equals(folder, root, StringComparison.OrdinalIgnoreCase) ||
             folder.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)))];
    }

    public static string FolderOf(LibraryFrameSnapshot frame) =>
        Path.GetDirectoryName(frame.SourcePath) is { } folder ? Path.TrimEndingDirectorySeparator(folder) : string.Empty;

    private IEnumerable<LibraryFrameSnapshot> Ordered(IReadOnlyList<string> ids)
    {
        Dictionary<string, LibraryFrameSnapshot> frames = Library.Frames
            .DistinctBy(frame => frame.Id)
            .ToDictionary(frame => frame.Id, StringComparer.Ordinal);
        return ids.Select(frames.GetValueOrDefault).OfType<LibraryFrameSnapshot>();
    }

    /// <summary>사용자는 직접 담은 컬렉션과 스마트 컬렉션, 저장한 검색을 모두 "컬렉션"이라 부릅니다.</summary>
    private IEnumerable<LibraryFrameSnapshot> InCollection(string name)
    {
        IEnumerable<(string Id, string Name, object Source)> all = Library.Collections
            .Select(item => (item.Id, item.Name, (object)item))
            .Concat(Library.StoredSearches
                .OrderBy(item => item.Kind != LibraryStoredSearchKind.SmartCollection)
                .Select(item => (item.Id, item.Name, (object)item)));
        return Match(name, [.. all], item => item.Id, item => item.Name, "collection").Source switch
        {
            LibraryCollectionSnapshot manual => Ordered(manual.FrameIds),
            LibraryStoredSearchSnapshot stored => Found(
                stored,
                LibraryFrameListItems.From(
                    [.. Library.Frames.Where(frame => !frame.IsPreviewScan)], Library.SourceAvailabilityByFrameId))
                .Select(item => item.Frame),
            _ => [],
        };
    }

    /// <summary>저장한 검색에 맞는 사진.</summary>
    public IReadOnlyList<LibraryFrameListItem> Found(
        LibraryStoredSearchSnapshot stored, IReadOnlyList<LibraryFrameListItem> items)
    {
        ArgumentNullException.ThrowIfNull(stored);
        IReadOnlyList<string> roll =
            Library.Rolls.FirstOrDefault(item => item.Id == Library.ActiveRollId)?.FrameIds ?? [];
        return LibraryFrameListItems.Filter(stored.Query.ToQuickFilters(roll).Apply(items), stored.Query.SearchText);
    }

    public LibraryCollectionSnapshot Collection(string name) =>
        Match(name, Library.Collections, item => item.Id, item => item.Name, "collection");

    public LibraryStoredSearchSnapshot StoredSearch(string name, LibraryStoredSearchKind kind) => Match(
        name,
        [.. Library.StoredSearches.Where(search => search.Kind == kind)],
        item => item.Id,
        item => item.Name,
        kind == LibraryStoredSearchKind.SmartCollection ? "smart collection" : "saved search");

    public LibraryRollSnapshot Roll(string name) =>
        Match(name, Library.Rolls, item => item.Id, item => item.Name ?? string.Empty, "roll");

    public static T Match<T>(
        string name,
        IReadOnlyList<T> items,
        Func<T, string> id,
        Func<T, string> title,
        string kind)
    {
        foreach (T item in items)
        {
            if (string.Equals(title(item), name, StringComparison.Ordinal))
            {
                return item;
            }
        }
        T[] matches = [.. items.Where(item =>
            string.Equals(title(item), name, StringComparison.OrdinalIgnoreCase) ||
            (name.Length >= MinimumPrefix && id(item).StartsWith(name, StringComparison.OrdinalIgnoreCase)))];
        return matches.Length switch
        {
            1 => matches[0],
            0 => throw new AgentToolException($"unknown {kind} {name}"),
            _ => throw new AgentToolException($"{kind} {name} is ambiguous; use its id"),
        };
    }
}

internal static class AgentPaths
{
    /// <summary><c>~</c> 와 환경 변수를 푼 전체 경로.</summary>
    public static string Full(string path)
    {
        string expanded = Environment.ExpandEnvironmentVariables(path);
        if (expanded == "~" || expanded.StartsWith("~/", StringComparison.Ordinal) ||
            expanded.StartsWith("~\\", StringComparison.Ordinal))
        {
            expanded = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
                expanded[1..].TrimStart('/', '\\'));
        }
        if (!Path.IsPathFullyQualified(expanded))
        {
            throw new AgentToolException($"{path} must be an absolute path");
        }
        try
        {
            return Path.TrimEndingDirectorySeparator(Path.GetFullPath(expanded));
        }
        catch (Exception error) when (error is ArgumentException or NotSupportedException or PathTooLongException)
        {
            throw new AgentToolException($"{path} is not a usable path");
        }
    }
}
