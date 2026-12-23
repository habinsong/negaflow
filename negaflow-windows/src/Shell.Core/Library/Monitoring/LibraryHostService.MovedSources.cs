using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell;

/// <summary>macOS <c>libraryRefreshStatusFormat</c> 의 세 숫자입니다.</summary>
public readonly record struct LibraryRefreshSummary(int Imported, int Relinked, int Offline);

public sealed partial class LibraryHostService
{
    private LibraryRefreshSummary? pendingRefreshSummary;
    private bool isLocatingSources;
    private bool locateSourcesAgain;
    private bool importAfterLocating;

    /// <summary>새로고침이나 폴더 변경 반영이 끝났습니다. UI dispatcher 에서만 납니다.</summary>
    public event EventHandler<LibraryRefreshSummary>? LibraryRefreshed;

    /// <summary>
    /// 옮겨진 원본을 따라가고, 등록 폴더의 새 사진을 가져오고, 사라진 원본을 오프라인으로 표시합니다.
    /// 폴더 전체를 다시 훑어 새 사진을 들이는 자리는 여기와 폴더 가져오기뿐입니다.
    /// </summary>
    public void RefreshLibrary() => LocateSources(importNewFiles: true);

    /// <summary>이미 가져온 원본의 이동만 따라갑니다. 새 사진은 가져오지 않습니다.</summary>
    public void FollowMovedSources() => LocateSources(importNewFiles: false);

    private void LocateSources(bool importNewFiles)
    {
        if (document is not { } open)
        {
            return;
        }
        importAfterLocating |= importNewFiles;
        if (isLocatingSources)
        {
            locateSourcesAgain = true;
            return;
        }
        isLocatingSources = true;
        IReadOnlyList<SourceProbe> probes = MovedSourceLocator.Probes(Frames);
        _ = Task.Run(() => MovedSourceLocator.Locate(probes)).ContinueWith(
            task => _ = dispatcher.TryEnqueue(() =>
            {
                isLocatingSources = false;
                if (!ReferenceEquals(document, open))
                {
                    return;
                }
                if (task.Status == TaskStatus.RanToCompletion)
                {
                    ApplyLocatedSources(open, task.Result);
                }
                if (locateSourcesAgain)
                {
                    locateSourcesAgain = false;
                    LocateSources(importNewFiles: false);
                }
            }),
            CancellationToken.None,
            TaskContinuationOptions.ExecuteSynchronously,
            TaskScheduler.Default);
    }

    private void ApplyLocatedSources(LibraryDocument open, SourceProbeResult located)
    {
        bool importNewFiles = importAfterLocating;
        importAfterLocating = false;
        RecordSourceReferences(open, located.References);

        HashSet<string> invalidated = new(StringComparer.Ordinal);
        int relinked = RelinkMovedSources(located, invalidated);
        IReadOnlyList<string> imported = importNewFiles ? ImportNewRegisteredFiles(open) : [];
        if (importNewFiles || relinked > 0)
        {
            PublishLibraryChange(imported, invalidated, new(imported.Count, relinked, 0));
        }
    }

    /// <summary>
    /// 표식은 사용자가 고친 값이 아니므로 되돌리기 칸도, 편집 알림도 만들지 않습니다.
    /// </summary>
    private void RecordSourceReferences(
        LibraryDocument open,
        IReadOnlyDictionary<string, string> references)
    {
        if (references.Count == 0)
        {
            return;
        }
        Dictionary<string, JsonObject> records = new(StringComparer.Ordinal);
        foreach (LibraryFrameSnapshot frame in Frames)
        {
            if (references.TryGetValue(frame.SourcePath, out string? reference) &&
                open.FrameRecord(frame.Id) is { } record)
            {
                JsonObject updated = (JsonObject)record.DeepClone();
                updated[LibraryFrameReader.SourceFileReferenceName] = reference;
                records[frame.Id] = updated;
            }
        }
        if (records.Count > 0 && open.ReplaceFrameRecords(records) == LibraryFrameError.None)
        {
            ScheduleSave();
        }
    }

    private int RelinkMovedSources(SourceProbeResult located, HashSet<string> invalidated)
    {
        int relinked = 0;
        foreach (IGrouping<string, SourceRelinkMapping> group in located.Moved.GroupBy(
            mapping => Path.GetDirectoryName(mapping.OldSourcePath) ?? string.Empty,
            StringComparer.OrdinalIgnoreCase))
        {
            string oldFolder = group.Key;
            SourceRelinkMapping[] mappings = [.. group];
            string[] newFolders = [.. mappings
                .Select(mapping => Path.GetDirectoryName(mapping.NewSourcePath) ?? string.Empty)
                .Distinct(StringComparer.OrdinalIgnoreCase)];
            HashSet<string> remaining = Frames
                .Where(frame => IsDirectChild(frame.SourcePath, oldFolder))
                .Select(frame => frame.SourcePath)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
            // 폴더째 이름이 바뀌었거나 옮겨졌을 때만 등록 폴더도 새 자리로 옮깁니다.
            bool folderMoved = newFolders.Length == 1 && !Directory.Exists(oldFolder) &&
                remaining.SetEquals(mappings.Select(mapping => mapping.OldSourcePath)) &&
                Folders.Any(folder => string.Equals(
                    folder.SourcePath, oldFolder, StringComparison.OrdinalIgnoreCase));
            LibrarySourceRelinkResult result = sourceController.Relink(document, new SourceRelinkPlan(
                mappings,
                [],
                folderMoved ? oldFolder : null,
                folderMoved ? newFolders[0] : null)
            {
                CompanionMappings = located.Companions,
            });
            if (!result.IsSuccess || result.UpdatedFrameCount == 0)
            {
                continue;
            }
            relinked += result.UpdatedSourceCount;
            HashSet<string> destinations = mappings
                .Select(mapping => mapping.NewSourcePath)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
            invalidated.UnionWith(Frames
                .Where(frame => destinations.Contains(frame.SourcePath))
                .Select(frame => frame.Id));
        }
        if (relinked > 0)
        {
            folderMonitor.Update(Folders.Select(folder => folder.SourcePath));
        }
        return relinked;
    }

    private IReadOnlyList<string> ImportNewRegisteredFiles(LibraryDocument open)
    {
        HashSet<string> before = Frames.Select(frame => frame.Id).ToHashSet(StringComparer.Ordinal);
        foreach (string folder in Folders.Select(folder => folder.SourcePath).Where(Directory.Exists).ToArray())
        {
            _ = importer.ImportFolders(open, [folder], DevelopmentProcess.DigitalColor);
        }
        return [.. Frames.Select(frame => frame.Id).Where(id => !before.Contains(id))];
    }

    private void PublishLibraryChange(
        IReadOnlyList<string> addedIds,
        HashSet<string> invalidated,
        LibraryRefreshSummary summary)
    {
        pendingRefreshSummary = summary;
        RefreshAvailability();
        LibraryContentChanged?.Invoke(this, new LibraryContentChangedEventArgs(
            addedIds, [], [.. invalidated]));
    }

    private void PublishPendingRefreshSummary()
    {
        if (pendingRefreshSummary is not { } summary)
        {
            return;
        }
        pendingRefreshSummary = null;
        int offline = Frames.Count(frame => !availability.IsAvailable(frame.Id));
        LibraryRefreshed?.Invoke(this, summary with { Offline = offline });
    }
}
