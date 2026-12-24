namespace Negaflow.Interop;

/// <summary>
/// 결함 마스크 한 장의 바이트입니다. 압축된 원본에서 만들면 네이티브로 넘길 때에만 풉니다.
/// </summary>
/// <remarks>
/// 푼 바이트를 요청에 그대로 담으면 결함 기록이 사는 동안 함께 남습니다. 기록은 라이브러리가 닫힐
/// 때까지 살아 있어, 적외선 기록 91장에서 푼 마스크만 2.9 GB 가 상주했습니다(실측 2026-12-23).
/// </remarks>
public readonly struct DevelopDefectPlane
{
    private readonly ReadOnlyMemory<byte> bytes;
    private readonly Action<Memory<byte>>? fill;

    public DevelopDefectPlane(ReadOnlyMemory<byte> bytes)
    {
        this.bytes = bytes;
        Length = bytes.Length;
    }

    /// <param name="length">푼 뒤의 바이트 수입니다.</param>
    /// <param name="fill">
    /// 그 길이의 버퍼를 채웁니다. 여러 스레드에서 불려도 되어야 하고, 못 채우면 예외를 냅니다.
    /// </param>
    public DevelopDefectPlane(int length, Action<Memory<byte>> fill)
    {
        ArgumentOutOfRangeException.ThrowIfNegative(length);
        ArgumentNullException.ThrowIfNull(fill);
        this.fill = fill;
        Length = length;
    }

    public int Length { get; }

    public void CopyTo(Memory<byte> destination)
    {
        Memory<byte> target = destination[..Length];
        if (fill is null)
        {
            bytes.CopyTo(target);
            return;
        }
        fill(target);
    }

    public byte[] ToArray()
    {
        byte[] result = new byte[Length];
        CopyTo(result);
        return result;
    }

    public static implicit operator DevelopDefectPlane(byte[] bytes) => new(bytes);

    public static implicit operator DevelopDefectPlane(ReadOnlyMemory<byte> bytes) => new(bytes);
}
