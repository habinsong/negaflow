using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Develop;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace Negaflow.Shell.Agent;

/// <summary>엔진으로 현상하고 WIC 로 풀고 묶습니다. 모두 작업 스레드에서 돕니다.</summary>
internal sealed class AgentImages : IAgentImages
{
    private const double JpegQuality = 0.85;
    private const int BytesPerPixel = 4;

    private readonly NativeDevelopExporterAdapter renderer = new();

    public Task<AgentPixels> RenderAsync(
        LibraryFrameSnapshot photo,
        int longEdge,
        CancellationToken cancellationToken) => Task.Run(() => Render(photo, (uint)longEdge), cancellationToken);

    public Task<AgentPixels?> DecodeAsync(byte[] encoded) => Task.Run(async () =>
    {
        try
        {
            using InMemoryRandomAccessStream stream = new();
            await stream.WriteAsync(encoded.AsBuffer());
            stream.Seek(0);
            BitmapDecoder decoder = await BitmapDecoder.CreateAsync(stream);
            PixelDataProvider provider = await decoder.GetPixelDataAsync(
                BitmapPixelFormat.Bgra8,
                BitmapAlphaMode.Ignore,
                new BitmapTransform(),
                ExifOrientationMode.IgnoreExifOrientation,
                ColorManagementMode.DoNotColorManage);
            return (AgentPixels?)new AgentPixels(
                provider.DetachPixelData(), (int)decoder.PixelWidth, (int)decoder.PixelHeight);
        }
        catch (Exception error) when (error is IOException or ArgumentException or NotSupportedException or
            System.Runtime.InteropServices.COMException)
        {
            return null;
        }
    });

    public Task<byte[]> EncodeJpegAsync(AgentPixels pixels) => Task.Run(async () =>
    {
        using InMemoryRandomAccessStream stream = new();
        BitmapPropertySet options = new()
        {
            ["ImageQuality"] = new BitmapTypedValue(JpegQuality, Windows.Foundation.PropertyType.Single),
        };
        BitmapEncoder encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.JpegEncoderId, stream, options);
        encoder.SetPixelData(
            BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore,
            (uint)pixels.Width, (uint)pixels.Height, 96, 96, pixels.Bgra);
        await encoder.FlushAsync();
        byte[] jpeg = new byte[stream.Size];
        stream.Seek(0);
        await stream.ReadAsync(jpeg.AsBuffer(), (uint)jpeg.Length, InputStreamOptions.None);
        return jpeg;
    });

    private AgentPixels Render(LibraryFrameSnapshot photo, uint edge)
    {
        // 미리보기는 파일을 쓰지 않지만 요청은 목적지를 요구합니다.
        DevelopRequestResult built = DevelopRequestFactory.Create(
            photo, Path.ChangeExtension(photo.SourcePath, ".agent.png"));
        if (built.Request is not { } request)
        {
            throw new AgentToolException($"this photo cannot be developed: {built.Refusal}");
        }
        byte[] pixels = new byte[checked((int)((long)edge * edge * BytesPerPixel))];
        DevelopExportResult result = renderer.PreviewBackground(request, edge, edge, pixels);
        if (!result.Succeeded || result.ImageWidth == 0 || result.ImageHeight == 0 ||
            result.ImageWidth > edge || result.ImageHeight > edge)
        {
            throw new AgentToolException($"developing failed at {result.FailedStage}: {result.FailureName}");
        }
        int length = checked((int)((long)result.ImageWidth * result.ImageHeight * BytesPerPixel));
        return new AgentPixels(pixels[..length], (int)result.ImageWidth, (int)result.ImageHeight);
    }
}
