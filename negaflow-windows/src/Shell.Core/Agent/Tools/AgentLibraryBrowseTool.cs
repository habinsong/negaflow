using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Print;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>폴더·컬렉션·롤 목록과 사진 검색.</summary>
internal sealed class AgentLibraryBrowseTool(
    LibraryHostService library,
    AgentPhotoIndex photos,
    IAgentPresets presets,
    Func<IReadOnlyList<ExportRecipe>> recipes,
    Func<IReadOnlyList<PrintLayoutTemplate>> templates) : IAgentTool
{
    private const int PageSize = 60;
    private const int MaximumPageSize = 200;
    private const int MaximumDetails = 20;

    private enum Subject { Photos, Photo, Folders, Collections, Rolls, Stacks, Presets, Duplicates }

    private static readonly (string, Subject)[] Subjects =
        [.. Enum.GetValues<Subject>().Select(subject => (AgentJson.Name(subject), subject))];

    private static readonly (string, LibrarySortKey)[] SortKeys =
        [.. Enum.GetValues<LibrarySortKey>().Select(key => (AgentJson.Name(key), key))];

    private readonly AgentPhotoSummary summary = new(library);

    public string Name => "library_browse";

    public AgentToolEffect EffectOf(AgentArguments arguments) => AgentToolEffect.Read;

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken) =>
        new((arguments.Choice("list", Subjects) ?? Subject.Photos) switch
        {
            Subject.Photo => AgentJson.Array(photos.Resolve(arguments).Take(MaximumDetails).Select(summary.Detail)),
            Subject.Folders => Folders(),
            Subject.Collections => Collections(),
            Subject.Rolls => AgentJson.Array(library.Rolls.Select(Roll)),
            Subject.Stacks => AgentJson.Array(library.Stacks.Select(stack => AgentJson.Fields(
                ("id", AgentPhotoIndex.Reference(stack.Id)),
                ("photos", AgentJson.Array(stack.FrameIds.Select(AgentPhotoIndex.Reference)))))),
            Subject.Presets => Presets(),
            Subject.Duplicates => await DuplicatesAsync(arguments, cancellationToken),
            _ => List(arguments),
        });

    private JsonObject List(AgentArguments arguments)
    {
        int limit = arguments.Int("limit", 1, MaximumPageSize) ?? PageSize;
        int offset = arguments.Int("offset", 0) ?? 0;
        IReadOnlyList<LibraryFrameSnapshot> source = arguments.Has("in") ? photos.Resolve(arguments, "in") : library.Frames;
        IReadOnlyList<LibraryFrameListItem> items = Search(
            LibraryFrameListItems.From(source, library.SourceAvailabilityByFrameId), arguments);
        items = LibrarySorter.Sort(
            items, arguments.Choice("sort", SortKeys) ?? LibrarySortKey.InputOrder,
            ascending: arguments.Bool("descending") != true);
        LibraryFrameListItem[] page = [.. items.Skip(offset).Take(limit)];
        int next = offset + page.Length;
        return AgentJson.Fields(
            ("total", items.Count),
            ("photos", AgentJson.Array(page.Select(item => summary.Brief(item.Frame)))),
            ("next_offset", next < items.Count ? next : null));
    }

    private IReadOnlyList<LibraryFrameListItem> Search(IReadOnlyList<LibraryFrameListItem> items, AgentArguments arguments)
    {
        LibraryStoredSearchSnapshot? stored =
            arguments.OptionalString("saved_search") is { } saved
                ? photos.StoredSearch(saved, LibraryStoredSearchKind.SavedSearch)
            : arguments.OptionalString("smart_collection") is { } smart
                ? photos.StoredSearch(smart, LibraryStoredSearchKind.SmartCollection)
            : null;
        if (stored is null)
        {
            AgentLibraryFilter filter = new(library, arguments);
            return [.. items.Where(filter.Matches)];
        }
        return photos.Found(stored, items);
    }

    /// <summary>파일 내용이 똑같은 사진 묶음. 가상 사본은 원본을 함께 쓰므로 뺍니다.</summary>
    private async Task<JsonArray> DuplicatesAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        ILookup<string, string> idsByPath = (arguments.Has("in") ? photos.Resolve(arguments, "in") : library.Frames)
            .Where(frame => !frame.IsVirtualCopy && !frame.IsPreviewScan)
            .ToLookup(frame => frame.SourcePath, frame => frame.Id, StringComparer.OrdinalIgnoreCase);
        string[] paths = [.. idsByPath.Select(group => group.Key)];
        List<(long Bytes, string[] Paths)> groups = await Task.Run(
            () => AgentDuplicates.Find(paths, cancellationToken), cancellationToken);
        return AgentJson.Array(groups.Select(group => AgentJson.Fields(
            ("bytes", group.Bytes),
            ("photos", AgentJson.Array(group.Paths.SelectMany(path => idsByPath[path].Select(id => AgentJson.Fields(
                ("id", AgentPhotoIndex.Reference(id)), ("file", path)))))))));
    }

    private JsonArray Folders()
    {
        Dictionary<string, int> counts = library.Frames
            .Where(frame => !frame.IsPreviewScan)
            .CountBy(AgentPhotoIndex.FolderOf, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(StringComparer.OrdinalIgnoreCase);
        HashSet<string> registered = new(
            library.Folders.Select(folder => Path.TrimEndingDirectorySeparator(folder.SourcePath)),
            StringComparer.OrdinalIgnoreCase);
        return AgentJson.Array(counts.Keys
            .Union(registered, StringComparer.OrdinalIgnoreCase)
            .Order(StringComparer.OrdinalIgnoreCase)
            .Select(path => AgentJson.Fields(
                ("path", path),
                ("photos", counts.GetValueOrDefault(path)),
                ("registered", AgentJson.Flag(registered.Contains(path))))));
    }

    private JsonArray Collections()
    {
        static JsonObject Item(string id, string name, string kind, int? count) => AgentJson.Fields(
            ("id", AgentPhotoIndex.Reference(id)), ("name", name), ("kind", kind), ("photos", count));
        return AgentJson.Array(library.Collections
            .Select(item => Item(item.Id, item.Name, "manual", item.FrameIds.Count))
            .Concat(library.StoredSearches.Select(item => Item(
                item.Id, item.Name,
                item.Kind == LibraryStoredSearchKind.SmartCollection ? "smart" : "saved_search", null))));
    }

    private JsonObject Roll(LibraryRollSnapshot roll) => AgentJson.Fields(
        ("id", AgentPhotoIndex.Reference(roll.Id)),
        ("name", roll.Name),
        ("kind", AgentJson.Name(roll.Kind)),
        ("film", roll.FilmType is { } film ? AgentDevelopNames.Name(AgentDevelopNames.FilmTypes, film) : null),
        ("photos", roll.FrameIds.Count),
        ("record", roll.Record is { } record
            ? AgentJson.Fields(
                ("code", record.Code), ("shot", AgentPhotoSummary.Shot(record.Shot)), ("notes", record.Notes))
            : null),
        ("active", AgentJson.Flag(library.ActiveRollId == roll.Id)));

    private JsonObject Presets()
    {
        static JsonObject Item(string id, string name) =>
            AgentJson.Fields(("id", AgentPhotoIndex.Reference(id)), ("name", name));
        return AgentJson.Fields(
            ("looks", AgentJson.Array(LookPresetLibrary.All.Select(look => Item(look.Id, look.Name)))),
            ("user_presets", AgentJson.Array(presets.All.Select(preset => Item(preset.Id.ToString("D"), preset.Name)))),
            ("export_recipes", AgentJson.Array(recipes().Select(recipe => Item(recipe.Id, recipe.Name)))),
            ("print_templates", AgentJson.Array(templates().Select(
                template => Item(template.Id.ToString("D"), template.Name)))));
    }
}
