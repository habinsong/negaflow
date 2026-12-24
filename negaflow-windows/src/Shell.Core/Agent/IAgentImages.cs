using Negaflow.Catalog;

namespace Negaflow.Shell.Agent;

/// <summary>화면에 보이는 색으로 그린 화소. BGRA 8비트이고 줄 사이 여백이 없습니다.</summary>
public sealed record AgentPixels(byte[] Bgra, int Width, int Height);

/// <summary>그림을 그리고 푸는 일. 코덱이 Windows 쪽에 있어 앱이 맡습니다.</summary>
public interface IAgentImages
{
    /// <summary>지금 설정으로 현상한 사진. 긴 변이 longEdge 를 넘지 않습니다.</summary>
    Task<AgentPixels> RenderAsync(LibraryFrameSnapshot photo, int longEdge, CancellationToken cancellationToken);

    Task<AgentPixels?> DecodeAsync(byte[] encoded);

    Task<byte[]> EncodeJpegAsync(AgentPixels pixels);
}
