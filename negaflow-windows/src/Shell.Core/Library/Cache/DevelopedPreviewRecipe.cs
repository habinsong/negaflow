using System.Security.Cryptography;

namespace Negaflow.Shell.Library;

/// <summary>
/// 현상 요청 하나를 가리키는 값입니다. 보정 값과 결함 편집을 따로 들고 있어, 결함이 그대로면
/// 마스크 바이트를 다시 만들지도 다시 비교하지도 않습니다.
/// </summary>
internal sealed class DevelopedPreviewRecipe(
    byte[] request,
    DevelopedPreviewCacheRecipeCodec.DefectPart defects)
{
    private readonly byte[] request = request;
    private readonly DevelopedPreviewCacheRecipeCodec.DefectPart defects = defects;

    internal bool Matches(DevelopedPreviewRecipe other) =>
        request.AsSpan().SequenceEqual(other.request) &&
        (ReferenceEquals(defects, other.defects) ||
         defects.Bytes.AsSpan().SequenceEqual(other.defects.Bytes));

    /// <summary>요청 바이트와 결함 몫의 해시를 이어 해시한 값입니다. 디스크 썸네일과 검출 결과가 씁니다.</summary>
    internal byte[] Sha256()
    {
        using IncrementalHash hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        hash.AppendData(request);
        hash.AppendData(defects.Sha256);
        return hash.GetHashAndReset();
    }
}
