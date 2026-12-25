using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Library;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>불러오기, 폴더·컬렉션·롤·스택 정리, 별점·깃발·메타데이터.</summary>
internal sealed class AgentLibraryEditTool(
    LibraryHostService library,
    AgentPhotoIndex photos,
    AgentRendering rendering,
    IAgentWorkspace workspace,
    IAgentPreferences preferences) : IAgentTool
{
    private const int ShownImports = 200;

    private static readonly string[] Actions =
    [
        "import", "create_folder", "rename_folder", "remove_folder", "move_files", "create_collection",
        "rename_collection", "delete_collection", "add_to_collection", "remove_from_collection", "save_search",
        "create_roll", "rename_roll", "delete_roll", "activate_roll", "move_to_roll", "roll_record", "fill_from_roll",
        "stack", "unstack", "rate", "metadata", "rename", "virtual_copy", "proof_copy", "remove_from_library",
        "trash_files", "relink", "refresh", "backup",
    ];

    private static readonly (string, FramePickState)[] Flags =
        [.. Enum.GetValues<FramePickState>().Select(state => (AgentJson.Name(state), state))];

    public string Name => "library_edit";

    public AgentToolEffect EffectOf(AgentArguments arguments) => arguments.OptionalString("action") switch
    {
        "trash_files" or "move_files" or "rename_folder" or "remove_from_library" or "remove_folder" =>
            AgentToolEffect.Destructive,
        "delete_collection" or "delete_roll" => AgentToolEffect.Risky,
        _ => AgentToolEffect.Change,
    };

    public IReadOnlyList<LibraryFrameSnapshot> AffectedPhotos(AgentArguments arguments)
    {
        if (!arguments.Has("photos"))
        {
            return [];
        }
        IReadOnlyList<LibraryFrameSnapshot> chosen = photos.Resolve(arguments);
        if (arguments.OptionalString("action") != "trash_files" ||
            SourceDeletionPlan.For(chosen, library.Frames) is not { } plan)
        {
            return chosen;
        }
        HashSet<string> lost = [.. plan.Groups.SelectMany(group => group.FrameIds)];
        return [.. library.Frames.Where(frame => lost.Contains(frame.Id))];
    }

    /// <summary>라이브러리 정리 가운데 차례 기록에 담기는 값은 별점과 깃발뿐입니다.</summary>
    public bool CanRevert(AgentArguments arguments) => arguments.OptionalString("action") == "rate";

    public string ApprovalDetail(AgentArguments arguments)
    {
        string? target = arguments.OptionalString("path") ?? arguments.OptionalString("folder") ??
            CollectionTitle(arguments.OptionalString("collection")) ?? RollTitle(arguments.OptionalString("roll"));
        string? name = arguments.OptionalString("name");
        string?[] lines =
        [
            target is null || name is null ? target ?? name : $"{target} → {name}",
            AgentToolText.List([.. arguments.Strings("paths")
                .Select(path => Path.GetFileName(path.TrimEnd('/', '\\')) is { Length: > 0 } file ? file : path)]),
            AgentToolText.List(this, arguments),
        ];
        return string.Join('\n', lines.OfType<string>());
    }

    private string? CollectionTitle(string? name) => name is null
        ? null
        : Find(() => photos.Collection(name))?.Name ??
          Find(() => photos.StoredSearch(name, LibraryStoredSearchKind.SmartCollection))?.Name ??
          Find(() => photos.StoredSearch(name, LibraryStoredSearchKind.SavedSearch))?.Name ?? name;

    private string? RollTitle(string? name) => name is null ? null : Find(() => photos.Roll(name))?.Name ?? name;

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        string action = arguments.OptionalString("action") ?? throw new AgentToolException("action is required");
        if (!Actions.Contains(action))
        {
            throw new AgentToolException($"action must be one of {string.Join(", ", Actions)}");
        }
        try
        {
            return action switch
            {
                "backup" => await BackUpAsync(),
                "trash_files" => await TrashAsync(arguments),
                _ => Run(action, arguments),
            };
        }
        finally
        {
            if (action is not ("rate" or "metadata" or "backup"))
            {
                workspace.FramesChanged();
            }
        }
    }

    /// <summary>설정 화면의 "지금 백업"과 같은 일. 몇 초가 걸려 화면 스레드에서 하지 않습니다.</summary>
    private async Task<AgentReply> BackUpAsync()
    {
        DateTimeOffset attempt = DateTimeOffset.Now;
        CatalogBackupCreateResult backup = await Task.Run(library.CreateBackup);
        preferences.UpdateBackup(settings => backup.IsSuccess
            ? settings with { LastAttemptAt = attempt, LastSuccessAt = attempt }
            : settings with { LastAttemptAt = attempt });
        return backup.IsSuccess
            ? AgentReply.Done
            : throw new AgentToolException($"the library could not be backed up ({backup.Error})");
    }

    private async Task<AgentReply> TrashAsync(AgentArguments arguments)
    {
        SourceDeletionPlan plan = SourceDeletionPlan.For(photos.Resolve(arguments), library.Frames) ??
            throw new AgentToolException("these photos own no original file; use remove_from_library");
        SourceTrashResult trashed = await SourceDeletionCoordinator.RunAsync(library, plan);
        return trashed.IsSuccess
            ? AgentReply.Done
            : throw new AgentToolException($"the files were not moved to the recycle bin ({trashed.Outcome}) {trashed.FailedPath}".TrimEnd());
    }

    private AgentReply Run(string action, AgentArguments arguments)
    {
        switch (action)
        {
            case "import":
                return Import(arguments);
            case "create_folder" or "rename_folder" or "remove_folder" or "move_files":
                return Folder(action, arguments);
            case "create_collection" or "rename_collection" or "delete_collection" or "add_to_collection" or
                "remove_from_collection" or "save_search":
                return Collection(action, arguments);
            case "create_roll" or "rename_roll" or "delete_roll" or "activate_roll" or "move_to_roll" or
                "roll_record" or "fill_from_roll":
                return Roll(action, arguments);
            case "stack":
                string stack = library.CreateStack(photos.Resolve(arguments).Select(frame => frame.Id)) ??
                    throw new AgentToolException("these photos cannot be stacked; pass two or more library photos");
                return new AgentReply(new JsonObject { ["stack"] = AgentPhotoIndex.Reference(stack) });
            case "unstack":
                foreach (string id in photos.Resolve(arguments)
                    .Select(frame => library.StackFor(frame.Id)?.Id).OfType<string>().Distinct().ToArray())
                {
                    Require(library.UngroupStack(id));
                }
                break;
            case "rate":
                Rate(arguments);
                break;
            case "metadata":
                Metadata(arguments);
                break;
            case "rename":
                Rename(arguments);
                break;
            case "virtual_copy":
                string[] copies = [.. photos.Resolve(arguments)
                    .Select(frame => library.CreateVirtualCopy(frame.Id)).OfType<string>()];
                Require(copies.Length > 0);
                return new AgentReply(AgentJson.Fields(
                    ("created", AgentJson.Array(copies.Select(AgentPhotoIndex.Reference)))));
            case "proof_copy":
                throw new AgentToolException("negaflow for Windows has no proof copies; use virtual_copy");
            case "remove_from_library":
                Require(library.RemoveFrames(photos.Resolve(arguments).Select(frame => frame.Id)) > 0);
                break;
            case "relink":
                return Relink(arguments);
            case "refresh":
                library.RefreshLibrary();
                break;
        }
        return AgentReply.Done;
    }

    private AgentReply Import(AgentArguments arguments)
    {
        string[] paths = [.. arguments.Strings("paths").Select(AgentPaths.Full)];
        if (paths.Length == 0)
        {
            throw new AgentToolException("paths is required");
        }
        string[] missing = [.. paths.Where(path => !Path.Exists(path))];
        if (missing.Length > 0)
        {
            throw new AgentToolException($"not found: {string.Join(", ", missing)}");
        }
        HashSet<string> before = new(library.Frames.Select(frame => frame.Id), StringComparer.Ordinal);
        List<string> problems = [];
        string[] folders = [.. paths.Where(Directory.Exists)];
        string[] files = [.. paths.Except(folders)];
        if (folders.Length > 0 && library.ImportFolders(folders, DevelopmentProcess.DigitalColor) is
            { IsSuccess: false } failed)
        {
            problems.Add(failed.CatalogError == CatalogStoreError.None ? "nothing to import" : failed.CatalogError.ToString());
        }
        if (files.Length > 0)
        {
            problems.AddRange(library.Import(files, DevelopmentProcess.DigitalColor).Rejected
                .Select(rejection => $"{Path.GetFileName(rejection.Path)}: {rejection.Refusal}"));
        }
        LibraryFrameSnapshot[] created = [.. library.Frames.Where(frame => !before.Contains(frame.Id))];
        if (workspace.DevelopsImports && created.Length > 0)
        {
            rendering.Queue(created);
        }
        return new AgentReply(AgentJson.Fields(
            ("imported", created.Length),
            ("photos", AgentJson.Array(created.Take(ShownImports).Select(frame => AgentPhotoIndex.Reference(frame.Id)))),
            ("message", problems.Count > 0 ? string.Join("; ", problems.Take(5))
                : created.Length == 0 ? "already in the library, or not a photo format negaflow reads" : null)));
    }

    /// <summary>옮겨진 원본을 다시 잇습니다. 사진 한 장이면 새 파일을, 폴더면 옛 폴더와 새 폴더를 받습니다.</summary>
    private AgentReply Relink(AgentArguments arguments)
    {
        if (arguments.Strings("paths") is not [string first, ..] || AgentPaths.Full(first) is not { } target ||
            !Path.Exists(target))
        {
            throw new AgentToolException("paths needs the new file or folder");
        }
        SourceRelinkPlan plan = (Directory.Exists(target)
            ? SourceRelinkPlanner.FolderPlan(AgentPaths.Full(arguments.String("path")), target, library.Frames)
            : SourceRelinkPlanner.FilePlan(photos.One(arguments).SourcePath, target)) ??
            throw new AgentToolException("the new file cannot replace this photo");
        LibrarySourceRelinkResult result = library.Relink(plan);
        return result is { IsSuccess: true, UpdatedFrameCount: > 0 }
            ? new AgentReply(new JsonObject { ["relinked"] = result.UpdatedFrameCount })
            : throw new AgentToolException("no photo matched; the files differ from the originals");
    }

    private AgentReply Folder(string action, AgentArguments arguments)
    {
        if (action == "move_files")
        {
            string destination = AgentPaths.Full(arguments.String("folder"));
            if (!Directory.Exists(destination))
            {
                throw new AgentToolException($"{destination} is not a folder");
            }
            SourceMoveOutcome outcome = library.MoveSources(photos.Resolve(arguments), destination);
            return outcome == SourceMoveOutcome.Moved
                ? AgentReply.Done
                : throw new AgentToolException(outcome switch
                {
                    SourceMoveOutcome.Collision => "a file with the same name is already in that folder",
                    SourceMoveOutcome.SourceMissing => "an original file is missing",
                    _ => "the files could not be moved",
                });
        }
        string path = AgentPaths.Full(arguments.String("path"));
        switch (action)
        {
            case "create_folder":
                string created = Child(path, arguments.String("name"));
                if (Path.Exists(created))
                {
                    throw new AgentToolException($"{created} already exists");
                }
                AttemptFile(() => Directory.CreateDirectory(created));
                return new AgentReply(new JsonObject { ["path"] = created });
            case "rename_folder":
                string renamed = Child(Path.GetDirectoryName(path) ?? path, arguments.String("name"));
                RenameFolder(path, renamed);
                return new AgentReply(new JsonObject { ["path"] = renamed });
            default:
                IReadOnlyList<LibraryFrameSnapshot> frames = photos.InFolder(path);
                Require(frames.Count > 0 && library.RemoveFrames(frames.Select(frame => frame.Id)) > 0);
                return AgentReply.Done;
        }
    }

    /// <summary>폴더 이름을 바꾸고 그 안의 사진을 새 자리에 다시 잇습니다. 잇지 못하면 이름을 되돌립니다.</summary>
    private void RenameFolder(string path, string renamed)
    {
        if (!Directory.Exists(path))
        {
            throw new AgentToolException($"{path} is not a folder");
        }
        if (Path.Exists(renamed) && !string.Equals(path, renamed, StringComparison.OrdinalIgnoreCase))
        {
            throw new AgentToolException($"{renamed} already exists");
        }
        bool hasPhotos = photos.InFolder(path).Count > 0;
        AttemptFile(() => Directory.Move(path, renamed));
        if (hasPhotos && !library.Relink(SourceRelinkPlanner.FolderPlan(path, renamed, library.Frames)).IsSuccess)
        {
            AttemptFile(() => Directory.Move(renamed, path));
            throw new AgentToolException("the photos in this folder could not follow the new name");
        }
    }

    private static string Child(string parent, string name)
    {
        if (!Directory.Exists(parent))
        {
            throw new AgentToolException($"{parent} is not an existing folder");
        }
        return name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || name is "." or ".."
            ? throw new AgentToolException($"{name} is not a usable folder name")
            : Path.Combine(parent, name);
    }

    private static void AttemptFile(Action action)
    {
        try
        {
            action();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            throw new AgentToolException(error.Message);
        }
    }

    private AgentReply Collection(string action, AgentArguments arguments)
    {
        switch (action)
        {
            case "create_collection" when !arguments.Has("filter"):
                Require(library.CreateCollection(
                    arguments.String("name"),
                    arguments.Has("photos") ? photos.Resolve(arguments).Select(frame => frame.Id) : []) is not null);
                break;
            case "create_collection" or "save_search":
                Require(library.CreateStoredSearch(
                    arguments.String("name"),
                    action == "save_search" ? LibraryStoredSearchKind.SavedSearch : LibraryStoredSearchKind.SmartCollection,
                    AgentLibraryFilter.ToStored(arguments)) is not null);
                break;
            case "add_to_collection" or "remove_from_collection":
                LibraryCollectionSnapshot target = photos.Collection(arguments.String("collection"));
                string[] ids = [.. photos.Resolve(arguments).Select(frame => frame.Id)];
                Require(library.SetCollectionFrames(
                    target.Id, action == "add_to_collection" ? target.FrameIds.Union(ids) : target.FrameIds.Except(ids)));
                break;
            default:
                RenameOrDeleteCollection(
                    arguments.String("collection"), action == "rename_collection" ? arguments.String("name") : null);
                break;
        }
        return AgentReply.Done;
    }

    /// <summary>수동·스마트 컬렉션과 저장한 찾기를 한 이름으로 부릅니다.</summary>
    private void RenameOrDeleteCollection(string name, string? title)
    {
        if (Find(() => photos.Collection(name)) is { } manual)
        {
            Require(title is null ? library.DeleteCollection(manual.Id) : library.RenameCollection(manual.Id, title));
            return;
        }
        LibraryStoredSearchSnapshot stored =
            Find(() => photos.StoredSearch(name, LibraryStoredSearchKind.SmartCollection)) ??
            photos.StoredSearch(name, LibraryStoredSearchKind.SavedSearch);
        Require(title is null ? library.DeleteStoredSearch(stored.Id) : library.RenameStoredSearch(stored.Id, title));
    }

    private static T? Find<T>(Func<T> search) where T : class
    {
        try
        {
            return search();
        }
        catch (AgentToolException)
        {
            return null;
        }
    }

    private AgentReply Roll(string action, AgentArguments arguments)
    {
        if (action == "create_roll")
        {
            string created = library.CreateRoll(
                arguments.String("name"),
                arguments.Choice("film_type", AgentDevelopNames.FilmTypes) ?? FilmType.ColorNegative, []) ??
                throw new AgentToolException("the roll could not be created");
            if (arguments.Has("photos"))
            {
                MoveToRoll(created, photos.Resolve(arguments));
            }
            if (arguments.Bool("activate") == true)
            {
                Require(library.SetActiveRoll(created));
            }
            return new AgentReply(new JsonObject { ["roll"] = AgentPhotoIndex.Reference(created) });
        }
        LibraryRollSnapshot roll = photos.Roll(arguments.String("roll"));
        switch (action)
        {
            case "rename_roll":
                Require(library.RenameRoll(roll.Id, arguments.String("name")));
                break;
            case "delete_roll":
                Require(library.DeleteRoll(roll.Id));
                break;
            case "activate_roll":
                Require(library.SetActiveRoll(roll.Id));
                break;
            case "move_to_roll":
                MoveToRoll(roll.Id, photos.Resolve(arguments));
                break;
            case "fill_from_roll":
                return new AgentReply(new JsonObject { ["filled"] = FillFromRoll(roll) });
            default:
                Require(library.SetRollRecord(roll.Id, new RollRecord(
                    arguments.OptionalString("code") ?? roll.Record?.Code,
                    Shot(arguments, roll.Record?.Shot),
                    arguments.OptionalString("notes") ?? roll.Record?.Notes)));
                break;
        }
        return AgentReply.Done;
    }

    /// <summary>한 원본에서 나온 사본은 같은 롤에 있어야 하므로 원본이 같은 사진을 함께 옮깁니다.</summary>
    private void MoveToRoll(string rollId, IReadOnlyList<LibraryFrameSnapshot> frames)
    {
        HashSet<string> sources = new(frames.Select(frame => frame.SourcePath), StringComparer.OrdinalIgnoreCase);
        string[] moved = [.. library.Frames.Where(frame => sources.Contains(frame.SourcePath)).Select(frame => frame.Id)];
        foreach (LibraryRollSnapshot other in library.Rolls.Where(item => item.Id != rollId).ToArray())
        {
            string[] kept = [.. other.FrameIds.Except(moved)];
            if (kept.Length != other.FrameIds.Count)
            {
                Require(library.SetRollFrames(other.Id, kept));
            }
        }
        LibraryRollSnapshot roll = library.Rolls.First(item => item.Id == rollId);
        Require(library.SetRollFrames(rollId, roll.FrameIds.Union(moved)));
    }

    private int FillFromRoll(LibraryRollSnapshot roll)
    {
        if (roll.Record is not { } record)
        {
            throw new AgentToolException("this roll has no record; set one with roll_record");
        }
        int filled = 0;
        foreach (LibraryFrameSnapshot frame in library.Frames.Where(frame => roll.FrameIds.Contains(frame.Id)).ToArray())
        {
            if (record.Filling(frame.AppMetadata?.FilmShot) is { } shot)
            {
                Write(frame, (frame.AppMetadata ?? new AppMetadataOverlay()) with { FilmShot = shot });
                ++filled;
            }
        }
        return filled;
    }

    private void Rate(AgentArguments arguments)
    {
        int? rating = arguments.Int("rating", 0, 5);
        FramePickState? flag = arguments.Choice("flag", Flags);
        if (rating is null && flag is null)
        {
            throw new AgentToolException("rating or flag is required");
        }
        foreach (LibraryFrameSnapshot frame in photos.Resolve(arguments))
        {
            AgentDevelopEdit.Check(library.Edit(
                frame.Id, new LibraryFrameEdit(frame.Tone, frame.ManualBase, Rating: rating, PickState: flag)));
        }
    }

    /// <summary>같은 원본을 쓰는 사본까지 번호를 함께 바꿉니다.</summary>
    private void Rename(AgentArguments arguments)
    {
        LibraryFrameSnapshot photo = photos.One(arguments);
        int number = arguments.Int("number", 1) ?? throw new AgentToolException("number is required");
        if (!LibraryFrameNaming.IsNumberAvailable(library.Frames, photo, number))
        {
            throw new AgentToolException($"photo number {number} is already used in this folder");
        }
        foreach (LibraryFrameSnapshot frame in library.Frames.Where(
            frame => string.Equals(frame.SourcePath, photo.SourcePath, StringComparison.OrdinalIgnoreCase)).ToArray())
        {
            AgentDevelopEdit.Check(library.Edit(frame.Id, new LibraryFrameEdit(
                frame.Tone, frame.ManualBase, DisplayName: LibraryFrameNaming.NumberSelection(number))));
        }
    }

    private void Metadata(AgentArguments arguments)
    {
        foreach (LibraryFrameSnapshot frame in photos.Resolve(arguments))
        {
            AppMetadataOverlay overlay = frame.AppMetadata ?? new AppMetadataOverlay();
            Write(frame, overlay with
            {
                Title = arguments.RawString("title") ?? overlay.Title,
                Caption = arguments.RawString("caption") ?? overlay.Caption,
                Copyright = arguments.RawString("copyright") ?? overlay.Copyright,
                Keywords = arguments.Has("keywords") ? arguments.Strings("keywords") : overlay.Keywords,
                FilmShot = Shot(arguments, overlay.FilmShot),
            });
        }
    }

    private void Write(LibraryFrameSnapshot frame, AppMetadataOverlay overlay)
    {
        AppMetadataOverlay written = overlay.Normalized() with
        {
            Revision = (frame.AppMetadata?.Revision ?? 0) + 1,
            UpdatedAt = DateTimeOffset.UtcNow,
        };
        if (!written.IsEmpty && !written.IsValid)
        {
            throw new AgentToolException("a field is too long or a shooting value is out of range");
        }
        AgentDevelopEdit.Check(library.EditFrameRecord(
            frame.Id, record => AppMetadataWriter.Apply(record, written.IsEmpty ? null : written)));
    }

    private static FilmShotMetadata? Shot(AgentArguments arguments, FilmShotMetadata? current)
    {
        if (!arguments.Has("shot"))
        {
            return current;
        }
        AgentArguments change = new(arguments["shot"]);
        string[] known =
        [
            "cameraMake", "cameraModel", "lensModel", "filmStock", "isoSpeed", "exposureTimeSeconds", "fNumber",
            "focalLengthMM",
        ];
        if (change.Fields.Any(field => !known.Contains(field.Key)))
        {
            throw new AgentToolException($"shot is not valid; use {string.Join(", ", known)}");
        }
        FilmShotMetadata shot = current ?? new FilmShotMetadata();
        // null 을 명시하면 그 칸을 지웁니다.
        string? Text(string key, string? old) => change.Fields.ContainsKey(key) ? change.RawString(key) : old;
        double? Number(string key, double? old) => change.Fields.ContainsKey(key) ? change.Double(key, 0) : old;
        return new FilmShotMetadata(
            Text("cameraMake", shot.CameraMake),
            Text("cameraModel", shot.CameraModel),
            Text("lensModel", shot.LensModel),
            Text("filmStock", shot.FilmStock),
            change.Fields.ContainsKey("isoSpeed") ? change.Int("isoSpeed", 1) : shot.IsoSpeed,
            Number("exposureTimeSeconds", shot.ExposureTimeSeconds),
            Number("fNumber", shot.FNumber),
            Number("focalLengthMM", shot.FocalLengthMm));
    }

    private static void Require(bool succeeded)
    {
        if (!succeeded)
        {
            throw new AgentToolException("the change was not accepted");
        }
    }
}
