using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent;

public enum AgentPermission
{
    /// <summary>읽기만 합니다.</summary>
    ReadOnly,

    /// <summary>모든 변경을 확인합니다.</summary>
    ConfirmAll,

    /// <summary>되돌릴 수 없는 일만 확인합니다.</summary>
    ConfirmRisky,

    /// <summary>원본 파일이나 사진의 보정을 잃는 일만 확인합니다.</summary>
    Automatic,
}

/// <summary>
/// 대화의 한 차례가 바꾼 사진을 그 차례 전으로 되돌립니다. 사진마다 처음 손대기 직전 값을 한 번만 적습니다.
/// </summary>
public sealed class AgentTurnHistory(LibraryHostService library)
{
    private const int MaximumTurnsPerConversation = 30;
    private const string ListName = "agentTurn";
    private const string EntryId = "before";
    private static readonly string[] PlainKeys = ["rating", "pickState"];

    public static IReadOnlyList<(string Name, AgentPermission Value)> PermissionNames { get; } =
    [
        ("read", AgentPermission.ReadOnly),
        ("ask", AgentPermission.ConfirmAll),
        ("risky", AgentPermission.ConfirmRisky),
        ("auto", AgentPermission.Automatic),
    ];

    private sealed record PhotoState(JsonArray Develop, JsonObject Plain, IReadOnlyList<DefectEditItem> Defects);

    private sealed record Turn(string Id)
    {
        public Dictionary<string, PhotoState> Photos { get; } = new(StringComparer.Ordinal);
    }

    private readonly Dictionary<string, List<Turn>> turns = new(StringComparer.Ordinal);
    private readonly Dictionary<string, AgentPermission> permissions = new(StringComparer.Ordinal);
    private readonly HashSet<string> active = new(StringComparer.Ordinal);

    public AgentPermission Permission(string? conversation) =>
        conversation is not null && permissions.TryGetValue(conversation, out AgentPermission permission)
            ? permission
            : AgentPermission.ConfirmRisky;

    public void Begin(string conversation, string turn, AgentPermission permission)
    {
        permissions[conversation] = permission;
        _ = active.Add(conversation);
        if (!turns.TryGetValue(conversation, out List<Turn>? list))
        {
            turns[conversation] = list = [];
        }
        list.Add(new Turn(turn));
        if (list.Count > MaximumTurnsPerConversation)
        {
            list.RemoveRange(0, list.Count - MaximumTurnsPerConversation);
        }
    }

    public void End(string conversation)
    {
        _ = active.Remove(conversation);
        if (turns.TryGetValue(conversation, out List<Turn>? list))
        {
            _ = list.RemoveAll(turn => turn.Photos.Count == 0);
        }
    }

    public void Record(IReadOnlyList<LibraryFrameSnapshot> photos, string? conversation)
    {
        if (conversation is null || !active.Contains(conversation) ||
            !turns.TryGetValue(conversation, out List<Turn>? list) || list.Count == 0)
        {
            return;
        }
        Turn turn = list[^1];
        foreach (LibraryFrameSnapshot photo in photos)
        {
            if (!turn.Photos.ContainsKey(photo.Id) && Capture(photo) is { } state)
            {
                turn.Photos.Add(photo.Id, state);
            }
        }
    }

    private PhotoState? Capture(LibraryFrameSnapshot photo)
    {
        if (library.FrameRecord(photo.Id) is not { } record)
        {
            return null;
        }
        // 사용자가 저장한 버전 목록과 섞이지 않게 다른 이름의 목록에 담아 값만 꺼냅니다.
        LibraryFrameWriteResult captured = LibraryVersions.Capture(
            record, EntryId, EntryId, DateTimeOffset.UtcNow, ListName);
        if (captured.FrameRecord?[ListName] is not JsonArray develop)
        {
            return null;
        }
        JsonObject plain = [];
        foreach (string key in PlainKeys)
        {
            if (record[key] is { } value)
            {
                plain[key] = value.DeepClone();
            }
        }
        return new PhotoState((JsonArray)develop.DeepClone(), plain, photo.DefectRecipe?.Items ?? []);
    }

    public IReadOnlyList<string> Revertible(string conversation) =>
        turns.TryGetValue(conversation, out List<Turn>? list)
            ? [.. list.Where(turn => turn.Photos.Count > 0).Select(turn => turn.Id)]
            : [];

    /// <summary>
    /// 고른 차례와 그 뒤 차례를 함께 되돌립니다. 뒤 차례의 값은 앞 차례 위에 쌓인 것이라 따로 남길 수 없습니다.
    /// </summary>
    public int Revert(string conversation, string turn)
    {
        if (!turns.TryGetValue(conversation, out List<Turn>? list) ||
            list.FindIndex(item => item.Id == turn) is var start && start < 0)
        {
            throw new AgentToolException("nothing to revert");
        }
        Dictionary<string, PhotoState> states = new(StringComparer.Ordinal);
        foreach (Turn item in list.Skip(start))
        {
            foreach ((string id, PhotoState state) in item.Photos)
            {
                _ = states.TryAdd(id, state);
            }
        }
        LibraryFrameSnapshot[] photos = [.. library.Frames.Where(frame => states.ContainsKey(frame.Id))];
        LibraryFrameError error = library.EditFrameRecordsUndoable(
            [.. photos.Select(photo => photo.Id)],
            LibraryHostService.UndoActions.DevelopAdjustment,
            (id, record) => Restore(record, states[id]));
        if (error != LibraryFrameError.None)
        {
            throw new AgentToolException($"the photos could not be reverted ({error})");
        }
        foreach (LibraryFrameSnapshot photo in photos)
        {
            RestoreDefects(photo.Id, states[photo.Id].Defects);
        }
        list.RemoveRange(start, list.Count - start);
        return photos.Length;
    }

    private static LibraryFrameWriteResult Restore(JsonObject record, PhotoState state)
    {
        record[ListName] = state.Develop.DeepClone();
        LibraryFrameWriteResult restored = LibraryVersions.Restore(record, EntryId, ListName);
        if (restored.FrameRecord is not { } updated)
        {
            return restored;
        }
        _ = updated.Remove(ListName);
        foreach (string key in PlainKeys)
        {
            if (state.Plain[key] is { } value)
            {
                updated[key] = value.DeepClone();
            }
            else
            {
                _ = updated.Remove(key);
            }
        }
        return new LibraryFrameWriteResult(updated, LibraryFrameError.None);
    }

    private void RestoreDefects(string id, IReadOnlyList<DefectEditItem> items)
    {
        LibraryFrameSnapshot? photo = library.Frames.FirstOrDefault(frame => frame.Id == id);
        IReadOnlyList<DefectEditItem> current = photo?.DefectRecipe?.Items ?? [];
        if (photo?.DefectRecipe is null || Same(current, items))
        {
            return;
        }
        // 적외선 칸은 백그라운드가 관리하므로 지금 것을 지킵니다.
        _ = new DevelopDefectEditor(library).ReplaceItems(photo, _ => items);
    }

    private static bool Same(IReadOnlyList<DefectEditItem> left, IReadOnlyList<DefectEditItem> right) =>
        left.Count == right.Count && left.Zip(right).All(pair =>
            pair.First.Id == pair.Second.Id && pair.First.Enabled == pair.Second.Enabled &&
            pair.First.Strength == pair.Second.Strength);
}
