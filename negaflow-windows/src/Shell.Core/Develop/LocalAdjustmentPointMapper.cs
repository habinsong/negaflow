using Negaflow.Catalog;

namespace Negaflow.Shell.Develop;

/// <summary>
/// 화면에 보이는 사진 위의 점을 부분 보정 마스크가 쓰는 원본 기준 0...1 좌표로 옮깁니다.
/// </summary>
/// <remarks>
/// macOS <c>LocalAdjustmentOverlay.basePoint(_:)</c> 자리입니다. 엔진은 크롭·회전·반전·원근보다
/// 먼저 부분 보정을 겁니다. 화면 좌표를 그대로 저장하면 변형이 걸린 사진에서 그린 자리와 다른
/// 곳이 밝아집니다. macOS 처럼 역변환한 뒤 0...1 로 자릅니다.
/// </remarks>
public static class LocalAdjustmentPointMapper
{
    /// <summary>원본 크기를 모르면 변형이 없는 사진만 옮길 수 있습니다.</summary>
    public static LocalDodgeBurnPoint? ToSource(LibraryFrameSnapshot frame, LocalDodgeBurnPoint display)
    {
        ArgumentNullException.ThrowIfNull(frame);
        if (frame.SourceMetadata is null && frame.ImageTransform == ImageTransformRecipe.Identity)
        {
            return Clamp(display.X, display.Y);
        }
        return DevelopDefectCoordinateMapper.TryMapBrushDisplayToRaw(
            frame,
            new DefectPoint(display.X, display.Y),
            out DefectPoint source)
            ? Clamp(source.X, source.Y)
            : null;
    }

    /// <summary>한 점이라도 옮기지 못하면 <see langword="null"/> 입니다.</summary>
    public static IReadOnlyList<LocalDodgeBurnPoint>? ToSource(
        LibraryFrameSnapshot frame,
        IReadOnlyList<LocalDodgeBurnPoint> display)
    {
        ArgumentNullException.ThrowIfNull(display);
        LocalDodgeBurnPoint[] mapped = new LocalDodgeBurnPoint[display.Count];
        for (int index = 0; index < mapped.Length; ++index)
        {
            if (ToSource(frame, display[index]) is not { } point)
            {
                return null;
            }
            mapped[index] = point;
        }
        return mapped;
    }

    private static LocalDodgeBurnPoint Clamp(double x, double y) =>
        new(Math.Clamp(x, 0.0, 1.0), Math.Clamp(y, 0.0, 1.0));
}
