using Negaflow.Catalog;
using Negaflow.Shell.Library;

namespace Negaflow.Shell.Agent;

/// <summary>바꾼 설정으로 사진을 다시 그립니다. 화면 스레드에서만 부릅니다.</summary>
public sealed class AgentRendering(LibraryHostService library, ThumbnailService? thumbnails)
{
    private const int ImmediateLimit = 4;

    /// <summary>아직 그리는 중인 사진 수.</summary>
    public int Pending { get; private set; }

    /// <summary>
    /// 몇 장이면 끝날 때까지 기다립니다. 많으면 뒤에서 그리게 두고 true 를 돌려줍니다.
    /// </summary>
    public async Task<bool> RenderAsync(IReadOnlyList<LibraryFrameSnapshot> photos, CancellationToken cancellationToken)
    {
        LibraryFrameSnapshot[] current = Current(photos);
        Task[] renders = [.. current.Select(photo => RenderAsync(photo))];
        if (current.Length > ImmediateLimit)
        {
            return true;
        }
        await Task.WhenAll(renders).WaitAsync(cancellationToken);
        return false;
    }

    /// <summary>기다리지 않고 뒤에서 그립니다.</summary>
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
        ++Pending;
        try
        {
            _ = await thumbnails.RerenderAsync(photo);
        }
        finally
        {
            --Pending;
        }
    }

    /// <summary>필름스트립에 보이는 그림. 아직 없으면 그려서 줍니다.</summary>
    public async Task<byte[]?> ThumbnailAsync(LibraryFrameSnapshot photo, CancellationToken cancellationToken)
    {
        if (thumbnails is null)
        {
            return null;
        }
        if (await Task.Run(() => thumbnails.TryGetOrLoad(photo), cancellationToken) is { } ready)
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
