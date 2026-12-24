using System.Buffers;
using System.IO.Compression;

namespace Negaflow.Catalog;

public static class DefectMaskCodec
{
    /// <summary>
    /// sidecar의 raw/zlib mask를 exact RGBA8 바이트로 풉니다. 크기나 stream 끝이 맞지 않으면
    /// 부분 데이터를 돌려주지 않습니다.
    /// </summary>
    public static bool TryDecodeRgba8(
        DefectMask mask,
        int width,
        int height,
        out byte[] data) =>
        TryDecode(mask, width, height, bytesPerPixel: 4, out data);

    public static bool TryDecodeR16LittleEndian(
        DefectMask mask,
        int width,
        int height,
        out byte[] data) =>
        TryDecode(mask, width, height, bytesPerPixel: 2, out data);

    /// <summary>
    /// 풀었을 때 정확히 폭 × 높이 × 화소당 바이트가 되는지만 셉니다. 푼 바이트는 남기지 않습니다.
    /// </summary>
    public static bool HasExactSize(DefectMask mask, int width, int height, int bytesPerPixel)
    {
        ArgumentNullException.ThrowIfNull(mask);
        return TryExpectedBytes(width, height, bytesPerPixel, out long expectedBytes) &&
            (mask.IsZlib
                ? DefectRecipeMaskCompression.HasExactZlibOutput(mask.Data, expectedBytes)
                : mask.Data.LongLength == expectedBytes);
    }

    /// <summary>마스크를 <paramref name="destination"/> 에 바로 풉니다. 길이가 다르면 예외입니다.</summary>
    public static void CopyTo(DefectMask mask, Span<byte> destination)
    {
        ArgumentNullException.ThrowIfNull(mask);
        if (!mask.IsZlib)
        {
            RequireLength(mask.Data.LongLength, destination.Length);
            mask.Data.CopyTo(destination);
            return;
        }
        using MemoryStream source = new(mask.Data, writable: false);
        using ZLibStream zlib = new(source, CompressionMode.Decompress, leaveOpen: true);
        zlib.ReadExactly(destination);
        RequireEnd(zlib, source);
    }

    /// <summary>
    /// RGBA8 마스크의 첫 채널만 화소당 한 바이트로 풉니다. 적외선 덩어리는 이 채널만 씁니다.
    /// </summary>
    public static void CopyFirstChannelTo(DefectMask mask, Span<byte> destination)
    {
        ArgumentNullException.ThrowIfNull(mask);
        long expectedBytes = destination.Length * 4L;
        if (!mask.IsZlib)
        {
            RequireLength(mask.Data.LongLength, expectedBytes);
            TakeFirstChannel(mask.Data, destination);
            return;
        }
        byte[] buffer = ArrayPool<byte>.Shared.Rent(64 * 1_024);
        try
        {
            using MemoryStream source = new(mask.Data, writable: false);
            using ZLibStream zlib = new(source, CompressionMode.Decompress, leaveOpen: true);
            int chunk = buffer.Length - (buffer.Length % 4);
            for (int written = 0; written < destination.Length;)
            {
                int pixels = Math.Min(chunk / 4, destination.Length - written);
                zlib.ReadExactly(buffer.AsSpan(0, pixels * 4));
                TakeFirstChannel(buffer, destination.Slice(written, pixels));
                written += pixels;
            }
            RequireEnd(zlib, source);
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(buffer);
        }
    }

    private static void TakeFirstChannel(ReadOnlySpan<byte> rgba, Span<byte> destination)
    {
        for (int pixel = 0; pixel < destination.Length; ++pixel)
        {
            destination[pixel] = rgba[pixel * 4];
        }
    }

    private static void RequireLength(long actual, long expected)
    {
        if (actual != expected)
        {
            throw new InvalidDataException("Defects mask size does not match its dimensions.");
        }
    }

    private static void RequireEnd(ZLibStream zlib, MemoryStream source)
    {
        if (zlib.ReadByte() != -1 || source.Position != source.Length)
        {
            throw new InvalidDataException("Defects mask stream has trailing data.");
        }
    }

    private static bool TryExpectedBytes(int width, int height, int bytesPerPixel, out long expectedBytes)
    {
        expectedBytes = 0L;
        if (width <= 0 || height <= 0)
        {
            return false;
        }
        long pixels = (long)width * height;
        if (pixels > DefectRecipeValidator.MaximumMaskPixels)
        {
            return false;
        }
        expectedBytes = pixels * bytesPerPixel;
        return expectedBytes <= int.MaxValue;
    }

    private static bool TryDecode(
        DefectMask mask,
        int width,
        int height,
        int bytesPerPixel,
        out byte[] data)
    {
        ArgumentNullException.ThrowIfNull(mask);
        data = [];
        if (!TryExpectedBytes(width, height, bytesPerPixel, out long expectedBytes))
        {
            return false;
        }

        if (!mask.IsZlib)
        {
            if (mask.Data.LongLength != expectedBytes)
            {
                return false;
            }
            data = mask.Data.ToArray();
            return true;
        }

        try
        {
            byte[] decoded = new byte[(int)expectedBytes];
            using MemoryStream source = new(mask.Data, writable: false);
            using ZLibStream zlib = new(source, CompressionMode.Decompress, leaveOpen: true);
            int offset = 0;
            while (offset < decoded.Length)
            {
                int read = zlib.Read(decoded, offset, decoded.Length - offset);
                if (read == 0)
                {
                    return false;
                }
                offset += read;
            }
            if (zlib.ReadByte() != -1 || source.Position != source.Length)
            {
                return false;
            }
            data = decoded;
            return true;
        }
        catch (Exception error) when (error is
            InvalidDataException or IOException or OutOfMemoryException)
        {
            data = [];
            return false;
        }
    }
}
