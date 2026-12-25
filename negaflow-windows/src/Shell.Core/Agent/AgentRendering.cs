using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Library;

namespace Negaflow.Shell.Agent;

/// <summary>바꾼 설정으로 사진을 다시 그립니다. 화면 스레드에서만 부릅니다.</summary>
public sealed class AgentRendering(LibraryHostService library, ThumbnailService? thumbnails)
{
    private static readonly TimeSpan Interval = TimeSpan.FromMilliseconds(50);

    private readonly Dictionary<string, int> pending = new(StringComparer.Ordinal);

    /// <summary>아직 그리는 중인 사진 수.</summary>
    public int Pending => pending.Count;

    public bool IsRendering(LibraryFrameSnapshot photo) => pending.ContainsKey(photo.Id);

    /// <summary><paramref name="report"/> 는 기다리는 동안 바뀐 진행을 받습니다. 끝나면 빈 값이 옵니다.</summary>
    public async Task WaitUntilRenderedAsync(
        IReadOnlyList<LibraryFrameSnapshot> photos,
        TimeSpan limit,
        Action<JsonObject>? report,
        CancellationToken cancellationToken)
    {
        long deadline = Environment.TickCount64 + (long)limit.TotalMilliseconds;
        int? shown = null;
        while (photos.Count(IsRendering) is > 0 and int left && Environment.TickCount64 < deadline)
        {
            if (left != shown)
            {
                report?.Invoke(new JsonObject
                {
                    ["tool"] = "develop_set", ["done"] = photos.Count - left, ["total"] = photos.Count,
                });
                shown = left;
            }
            await Task.Delay(Interval, cancellationToken);
        }
        if (shown is not null)
        {
            report?.Invoke([]);
        }
    }

    /// <summary>뒤에서 그립니다.</summary>
    public void Queue(IReadOnlyList<LibraryFrameSnapshot> photos)
    {
        foreach (LibraryFrameSnapshot photo in Current(photos))
        {
            _ = RenderAsync(photo);
        }
    }

    private async Task RenderAsync(LibraryFrameSnapshot photo)
    {
        if (thumbnails is null)
        {
            return;
        }
        pending[photo.Id] = pending.GetValueOrDefault(photo.Id) + 1;
        try
        {
            _ = await thumbnails.RerenderAsync(photo);
        }
        finally
        {
            if (--pending[photo.Id] == 0)
            {
                _ = pending.Remove(photo.Id);
            }
        }
    }

    /// <summary>필름스트립에 보이는 그림. 없거나 옛 값으로 그린 것이면 다시 그리고, 못 그리면 있는 것을 줍니다.</summary>
    public async Task<byte[]?> ThumbnailAsync(LibraryFrameSnapshot photo, CancellationToken cancellationToken)
    {
        if (thumbnails is null)
        {
            return null;
        }
        if (await Task.Run(() => thumbnails.TryGetCurrent(photo), cancellationToken) is { } ready)
        {
            return ready;
        }
        await RenderAsync(photo).WaitAsync(cancellationToken);
        return thumbnails.TryGet(photo.Id);
    }

    /// <summary>편집 전에 받아 둔 사진을 지금 값으로 바꿉니다.</summary>
    public LibraryFrameSnapshot[] Current(IEnumerable<LibraryFrameSnapshot> photos)
    {
        Dictionary<string, LibraryFrameSnapshot> frames = library.Frames.ToDictionary(
            frame => frame.Id, StringComparer.Ordinal);
        return [.. photos.Select(photo => frames.GetValueOrDefault(photo.Id)).OfType<LibraryFrameSnapshot>()];
    }
}
