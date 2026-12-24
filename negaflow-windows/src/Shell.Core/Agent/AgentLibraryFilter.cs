using System.Globalization;
using Negaflow.Catalog;

namespace Negaflow.Shell.Agent;

/// <summary>모델이 쓰기 쉬운 짧은 조건으로 사진을 고릅니다.</summary>
internal sealed class AgentLibraryFilter
{
    private enum ExportState { Never, Succeeded }

    private enum EditState { Unedited, Edited }

    private static readonly (string, FramePickState)[] Flags = Names<FramePickState>();
    private static readonly (string, ExportState)[] ExportStates = Names<ExportState>();
    private static readonly (string, EditState)[] EditStates = Names<EditState>();
    private static readonly (string, LibrarySourceAvailability)[] Sources =
        [("online", LibrarySourceAvailability.Online), ("offline", LibrarySourceAvailability.Offline)];

    private static readonly string[] TextFields =
    [
        "camera", "displayName", "fileName", "film", "folder", "keywords", "lens", "roll", "titleDescription",
    ];

    private static readonly string[] OtherNames =
    [
        "defects", "edit_state", "export_state", "film_type", "flag", "infrared", "match", "rating_max",
        "rating_min", "source", "text", "virtual_copy",
    ];

    private readonly LibraryHostService library;
    private readonly List<Func<LibraryFrameListItem, bool>> conditions = [];
    private readonly bool matchesAny;

    public AgentLibraryFilter(LibraryHostService library, AgentArguments arguments)
    {
        this.library = library;
        AgentArguments filter = new(arguments["filter"]);
        // 모르는 조건을 버리면 모델은 걸러진 목록이라고 믿습니다.
        if (filter.Fields.Select(field => field.Key).FirstOrDefault(key => !IsKnown(key)) is { } unknown)
        {
            throw new AgentToolException(
                $"unknown filter {unknown}; use {string.Join(", ", TextFields.Concat(OtherNames).Order(StringComparer.Ordinal))}");
        }
        matchesAny = filter.OptionalString("match") == "any";
        Text = SearchText(arguments, filter);
        if (Text is { } phrase)
        {
            conditions.Add(item => TextFields.Any(field => Values(field, item).Any(value => Contains(value, phrase))));
        }
        foreach (string field in TextFields)
        {
            string[] wanted = [.. filter.Strings(field).Select(WithoutWildcards).Where(text => text.Length > 0)];
            if (wanted.Length > 0)
            {
                conditions.Add(item => Values(field, item).Any(value => wanted.Any(text => Contains(value, text))));
            }
        }
        if (filter.Int("rating_min", 0, 5) is { } minimum)
        {
            conditions.Add(item => item.Rating >= minimum);
        }
        if (filter.Int("rating_max", 0, 5) is { } maximum)
        {
            conditions.Add(item => item.Rating <= maximum);
        }
        AddChoice(filter, "flag", Flags, item => item.PickState);
        AddChoice(filter, "film_type", AgentDevelopNames.FilmTypes, item => item.Frame.Route.FilmType);
        AddChoice(filter, "edit_state", EditStates, item => IsEdited(item.Frame) ? EditState.Edited : EditState.Unedited);
        AddChoice(filter, "source", Sources, item => item.Availability);
        if (filter.Choices("export_state", ExportStates).Count > 0)
        {
            throw new AgentToolException("negaflow for Windows keeps no export history; leave out export_state");
        }
        AddFlag(filter, "virtual_copy", item => item.Frame.IsVirtualCopy);
        AddFlag(filter, "infrared", item => !string.IsNullOrEmpty(item.Frame.InfraredPath));
        AddFlag(filter, "defects", item => item.Frame.DefectRecipe is { Items.Count: > 0 });
    }

    public string? Text { get; }

    public bool Matches(LibraryFrameListItem item) => conditions.Count == 0 || (matchesAny
        ? conditions.Any(condition => condition(item))
        : conditions.All(condition => condition(item)));

    /// <summary>
    /// 앱에 저장하는 찾기로 옮깁니다. 앱이 저장하지 못하는 조건을 빼고 저장하면 다른 사진이 모이므로 거절합니다.
    /// </summary>
    public static LibraryStoredQuery ToStored(AgentArguments arguments)
    {
        AgentArguments filter = new(arguments["filter"]);
        string[] storable = ["defects", "flag", "infrared", "match", "rating_min", "source", "text"];
        IReadOnlyList<FramePickState> flags = filter.Choices("flag", Flags);
        IReadOnlyList<LibrarySourceAvailability> sources = filter.Choices("source", Sources);
        bool isStorable = filter.Fields.All(field => storable.Contains(field.Key)) &&
            filter.OptionalString("match") != "any" &&
            filter.Bool("infrared") != false && filter.Bool("defects") != false &&
            !flags.Contains(FramePickState.Unflagged) && !sources.Contains(LibrarySourceAvailability.Online);
        if (!isStorable)
        {
            throw new AgentToolException(
                "a saved search can hold text, rating_min, flag picked or rejected, source offline, infrared true and defects true");
        }
        return new LibraryStoredQuery
        {
            SearchText = SearchText(arguments, filter) ?? string.Empty,
            MinimumRating = filter.Int("rating_min", 1, 5),
            Picked = flags.Contains(FramePickState.Picked),
            Rejected = flags.Contains(FramePickState.Rejected),
            Offline = sources.Count > 0,
            Infrared = filter.Bool("infrared") == true,
            DefectRecipe = filter.Bool("defects") == true,
        };
    }

    private static string? SearchText(AgentArguments arguments, AgentArguments filter) =>
        (arguments.OptionalString("text") ?? filter.OptionalString("text")) is { } text &&
        WithoutWildcards(text) is { Length: > 0 } phrase ? phrase : null;

    /// <summary>모델은 부분 일치에도 <c>*이름*</c> 을 자주 씁니다. 글자 그대로 찾으면 늘 0장이 나옵니다.</summary>
    private static string WithoutWildcards(string text) => text.Trim('*', ' ');

    /// <summary>불러온 그대로인지. 현상 값과 자리·결함 편집이 하나라도 있으면 고친 사진입니다.</summary>
    private static bool IsEdited(LibraryFrameSnapshot photo) =>
        AgentDevelopFields.Changes(photo).Count > 0 || photo.LocalDodgeBurn.Count > 0 ||
        photo.ImageTransform != ImageTransformRecipe.Identity || photo.DefectRecipe is { Items.Count: > 0 };

    private static bool IsKnown(string key) =>
        key == "scannerDevice"
            ? throw new AgentToolException("negaflow for Windows does not record the scanner; leave out scannerDevice")
            : TextFields.Contains(key) || OtherNames.Contains(key);

    /// <summary>화면의 찾기처럼 띄어쓰기·대소문자·악센트를 가리지 않습니다.</summary>
    private static bool Contains(string value, string text) =>
        CultureInfo.InvariantCulture.CompareInfo.IndexOf(
            Compact(value), Compact(text),
            CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace | CompareOptions.IgnoreWidth) >= 0;

    private static string Compact(string value) => string.Concat(value.Where(letter => !char.IsWhiteSpace(letter)));

    private IEnumerable<string> Values(string field, LibraryFrameListItem item)
    {
        LibraryFrameSnapshot photo = item.Frame;
        AppMetadataOverlay? overlay = photo.AppMetadata;
        string?[] values = field switch
        {
            "camera" => [overlay?.FilmShot?.CameraMake, overlay?.FilmShot?.CameraModel],
            "lens" => [overlay?.FilmShot?.LensModel],
            "film" => [overlay?.FilmShot?.FilmStock, AgentDevelopNames.Name(AgentDevelopNames.FilmTypes, photo.Route.FilmType)],
            "keywords" => [.. overlay?.Keywords ?? []],
            "roll" => [library.RollFor(photo.Id)?.Name],
            "folder" => [AgentPhotoIndex.FolderOf(photo)],
            "fileName" => [Path.GetFileName(photo.SourcePath)],
            "displayName" => [item.DisplayName],
            _ => [overlay?.Title, overlay?.Caption],
        };
        return values.OfType<string>();
    }

    private void AddChoice<T>(
        AgentArguments filter,
        string key,
        IReadOnlyList<(string Name, T Value)> choices,
        Func<LibraryFrameListItem, T> read) where T : struct
    {
        IReadOnlyList<T> wanted = filter.Choices(key, choices);
        if (wanted.Count > 0)
        {
            conditions.Add(item => wanted.Contains(read(item)));
        }
    }

    private void AddFlag(AgentArguments filter, string key, Func<LibraryFrameListItem, bool> read)
    {
        if (filter.Bool(key) is { } wanted)
        {
            conditions.Add(item => read(item) == wanted);
        }
    }

    private static (string, T)[] Names<T>() where T : struct, Enum =>
        [.. Enum.GetValues<T>().Select(value => (AgentJson.Name(value), value))];
}
