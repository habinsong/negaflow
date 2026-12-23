using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell.Develop;

/// <summary>
/// 고른 사진 전부에 거는 편집입니다. 되돌리기는 묶음 하나이고, 보고 있는 사진이 선택 밖이면 그
/// 사진 하나만 바꿉니다.
/// </summary>
internal static class DevelopSelectionEdit
{
    public static IReadOnlyList<LibraryFrameSnapshot> Targets(
        LibraryHostService host,
        LibraryFrameSnapshot active)
    {
        IReadOnlyList<LibraryFrameSnapshot> selection = host.SelectedFrameIds.Contains(active.Id)
            ? host.SelectedFrames : [active];
        return [.. selection.DistinctBy(frame => frame.Id)];
    }

    public static DevelopEditResult Apply(
        LibraryHostService host,
        IReadOnlyList<LibraryFrameSnapshot> frames,
        Func<JsonObject, LibraryFrameSnapshot, LibraryFrameWriteResult> edit,
        string? gesture = null)
    {
        var targets = frames.ToDictionary(frame => frame.Id);
        LibraryFrameError error = host.EditFrameRecordsUndoable(
            [.. targets.Keys], LibraryHostService.UndoActions.DevelopAdjustment,
            (id, record) => edit(record, targets[id]),
            gesture);
        return new(error, error == LibraryFrameError.None);
    }
}
