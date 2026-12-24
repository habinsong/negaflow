using Negaflow.Catalog;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent;

/// <summary>여러 사진의 현상 설정을 되돌리기 한 단계로 씁니다.</summary>
internal static class AgentDevelopEdit
{
    /// <summary>
    /// 한 장이라도 값이 맞지 않으면 아무것도 바꾸지 않습니다. 먼저 모두 계산하고 나서 넣습니다.
    /// </summary>
    public static void Apply(
        LibraryHostService library,
        IReadOnlyList<LibraryFrameSnapshot> photos,
        Func<LibraryFrameSnapshot, LibraryFrameSnapshot> change)
    {
        Dictionary<string, (LibraryFrameSnapshot Before, LibraryFrameSnapshot After)> results = new(StringComparer.Ordinal);
        foreach (LibraryFrameSnapshot photo in photos)
        {
            results[photo.Id] = (photo, change(photo));
        }
        Check(library.EditFrameRecordsUndoable(
            [.. results.Keys],
            LibraryHostService.UndoActions.DevelopAdjustment,
            (id, record) => DevelopSettingsTransfer.Paste(
                record, results[id].After, results[id].Before, DevelopSettingsPasteScope.All)));
    }

    public static void Check(LibraryFrameError error)
    {
        if (error != LibraryFrameError.None)
        {
            throw new AgentToolException($"negaflow did not accept the change ({error})");
        }
    }

    /// <summary>보이는 사진 위의 점을 원본 좌표로 옮깁니다. 사진 밖이면 null 입니다.</summary>
    public static (double X, double Y)? SourcePoint(LibraryFrameSnapshot photo, (double X, double Y) point) =>
        photo.SourceMetadata is { } source && DevelopDisplayGeometry.TryMapDisplayToCoveredRaw(
            photo.ImageTransform, source.PixelWidth, source.PixelHeight, point.X, point.Y,
            out double x, out double y)
            ? (x, y)
            : null;
}
