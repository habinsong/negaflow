using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell;

internal sealed class LibraryDocumentProjection
{
    private readonly CatalogSession session;
    private readonly List<string> rowIds;
    private readonly List<JsonObject> payloads;
    private readonly Dictionary<CatalogEntityTable, IReadOnlyList<CatalogEntityRow>> retainedRows;
    private readonly Dictionary<string, DefectRecipeSnapshot> defectRecipes;
    private readonly LibraryDefectRevisionTracker defectRevisions;
    private readonly HashSet<string> defectRestorePending;
    private readonly Action markDirty;
    private readonly LibraryFrameProjectionCache frameCache = new();

    internal LibraryDocumentProjection(
        CatalogSession session,
        List<string> rowIds,
        List<JsonObject> payloads,
        Dictionary<CatalogEntityTable, IReadOnlyList<CatalogEntityRow>> retainedRows,
        Dictionary<string, DefectRecipeSnapshot> defectRecipes,
        LibraryDefectRevisionTracker defectRevisions,
        HashSet<string> defectRestorePending,
        Action markDirty)
    {
        this.session = session;
        this.rowIds = rowIds;
        this.payloads = payloads;
        this.retainedRows = retainedRows;
        this.defectRecipes = defectRecipes;
        this.defectRevisions = defectRevisions;
        this.defectRestorePending = defectRestorePending;
        this.markDirty = markDirty;
    }

    internal List<LibraryFolderSnapshot> Folders { get; } = [];
    internal List<LibraryCollectionSnapshot> Collections { get; } = [];
    internal List<LibraryStackSnapshot> Stacks { get; } = [];
    internal List<LibraryRollSnapshot> Rolls { get; } = [];
    internal List<LibraryStoredSearchSnapshot> StoredSearches { get; } = [];
    internal List<LibraryFrameSnapshot> Frames { get; } = [];
    internal List<LibraryFrameIssue> Issues { get; } = [];

    /// <summary>
    /// 되돌려서 살린 사진의 수리 코드입니다. 사진은 목록에 그대로 있고, 무엇을 되돌렸는지만
    /// 진단에 남습니다.
    /// </summary>
    internal List<string> Repairs { get; } = [];
    internal Dictionary<string, int> IndexById { get; } = new(StringComparer.Ordinal);

    internal void ProjectFrames()
    {
        markDirty();
        Frames.Clear();
        Issues.Clear();
        IndexById.Clear();
        Repairs.Clear();
        for (int index = 0; index < payloads.Count; index++)
        {
            LibraryFrameProjectionCache.Entry entry = frameCache.Read(payloads[index], Repairs);
            if (entry.Read.Frame is not { } frame)
            {
                Issues.Add(new LibraryFrameIssue(
                    index, rowIds[index], entry.Read.Error, entry.Read.RouteError));
                continue;
            }
            DefectRecipeSnapshot? recipe = null;
            if (entry.DeclaresDefectEdits)
            {
                // 기록을 읽지 못한 사진도 목록에 둡니다(macOS defectEditsNeedRestore). 예전에는
                // "읽지 못한 사진" 으로 빠져 라이브러리에서 사라졌습니다.
                if (!defectRestorePending.Contains(rowIds[index]) &&
                    !defectRecipes.TryGetValue(rowIds[index], out recipe))
                {
                    recipe = Guid.TryParseExact(rowIds[index], "D", out Guid frameId)
                        ? session.ReadDefectRecipe(frameId).Snapshot
                        : null;
                    if (recipe is not null)
                    {
                        defectRecipes[rowIds[index]] = recipe;
                    }
                    else
                    {
                        defectRestorePending.Add(rowIds[index]);
                    }
                }
                if (recipe is not null)
                {
                    defectRevisions.Observe(rowIds[index], recipe.RecipeRevision);
                }
            }
            else
            {
                defectRecipes.Remove(rowIds[index]);
                defectRestorePending.Remove(rowIds[index]);
            }
            frame = entry.WithDefects(frame, recipe, defectRevisions.Current(rowIds[index]));
            Frames.Add(frame);
            IndexById[frame.Id] = index;
        }
    }

    internal void ProjectStoredSearches()
    {
        markDirty();
        StoredSearches.Clear();
        foreach ((CatalogEntityTable table, LibraryStoredSearchKind kind) in new[]
        {
            (CatalogEntityTable.SmartCollections, LibraryStoredSearchKind.SmartCollection),
            (CatalogEntityTable.SavedSearches, LibraryStoredSearchKind.SavedSearch),
        })
        {
            foreach (CatalogEntityRow row in retainedRows[table])
            {
                if (LibraryStoredSearchRecord.TryRead(row, kind, out LibraryStoredSearchSnapshot search))
                {
                    StoredSearches.Add(search);
                }
            }
        }
    }

    internal void ProjectRolls()
    {
        markDirty();
        Rolls.Clear();
        foreach (CatalogEntityRow row in retainedRows[CatalogEntityTable.Rolls])
        {
            if (LibraryRollRecordCodec.TryRead(row, out LibraryRollSnapshot roll))
            {
                Rolls.Add(roll);
            }
        }
    }

    internal void ProjectStacks()
    {
        markDirty();
        Stacks.Clear();
        foreach (CatalogEntityRow row in retainedRows[CatalogEntityTable.Stacks])
        {
            if (LibraryStackRecord.TryRead(row, out LibraryStackSnapshot stack))
            {
                Stacks.Add(stack);
            }
        }
    }

    internal void ProjectCollections()
    {
        markDirty();
        Collections.Clear();
        foreach (CatalogEntityRow row in retainedRows[CatalogEntityTable.ManualCollections])
        {
            if (LibraryCollectionRecord.TryRead(row, out LibraryCollectionSnapshot collection))
            {
                Collections.Add(collection);
            }
        }
    }

    internal void ProjectFolders()
    {
        markDirty();
        Folders.Clear();
        HashSet<string> seenPaths = new(StringComparer.OrdinalIgnoreCase);
        foreach (CatalogEntityRow row in retainedRows[CatalogEntityTable.Folders])
        {
            if (LibraryFolderRecord.TryRead(row, out LibraryFolderSnapshot folder) &&
                seenPaths.Add(folder.SourcePath))
            {
                Folders.Add(folder);
            }
        }
    }
}
