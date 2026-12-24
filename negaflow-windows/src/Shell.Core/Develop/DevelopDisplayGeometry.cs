using Negaflow.Catalog;
using Negaflow.Shell.Develop.Perspective;

namespace Negaflow.Shell;

/// <summary>
/// 화면에 보이는 사진 위의 한 점을 원본 파일 위의 한 점으로 되돌립니다.
/// </summary>
/// <remarks>
/// <para>
/// 결함 편집(치유 브러시·복제 도장)은 <b>원본 이미지의 정규 좌표, 좌상단 원점</b>으로 저장되고
/// 그대로 엔진에 갑니다(<c>defect_heal_brush.h</c>). 그런데 캔버스가 주는 점은 회전·반전·
/// 수평보정·크롭이 모두 적용된 <b>표시 좌표</b>입니다. 이 둘을 그냥 이으면 변형이 걸린 프레임에서
/// 엉뚱한 자리를 지웁니다.
/// </para>
/// <para>
/// 엔진이 적용하는 순서는 <c>imaging/image_transform.cpp</c> 기준으로
/// orient(90° 회전 + 반전) → straighten → crop 입니다. 세 단계 모두 구현이 이미
/// "출력 좌표 → 입력 좌표" 형태라서, 여기서는 그 식을 같은 방향으로 이어 붙이기만 하면 됩니다.
/// 뒤집어 푸는 것이 아니라 같은 식을 다시 쓰는 것이므로 두 쪽이 어긋날 여지가 적습니다.
/// </para>
/// <para>
/// 정규 좌표 0 과 1 은 첫 화소와 마지막 화소의 <b>중심</b>입니다. 네이티브 straighten 이
/// <c>(n-1)/2</c> 를 중심으로 쓰므로 같은 규약을 따릅니다.
/// </para>
/// </remarks>
public static class DevelopDisplayGeometry
{
    /// <summary>네이티브와 같은 판정입니다. 이보다 작은 각도는 수평보정을 걸지 않습니다.</summary>
    private const double StraightenThreshold = 1.0e-4;

    /// <summary>
    /// 변형 단계마다의 크기입니다. 표시→원본과 원본→표시가 <b>같은 수</b>를 써야 서로의 역이
    /// 됩니다 — 두 벌로 두면 언젠가 한쪽만 고쳐지고, 두 방향이 어긋나면 복제 도장이 커서와 다른
    /// 자리의 화소를 보여 줍니다.
    /// </summary>
    private readonly record struct TransformStages(
        double Width,
        double Height,
        double OrientedWidth,
        double OrientedHeight,
        PerspectiveMapping? Perspective,
        double CorrectedWidth,
        double CorrectedHeight,
        bool Straightened,
        double StraightenedWidth,
        double StraightenedHeight,
        double CropLeft,
        double CropTop,
        double CroppedWidth,
        double CroppedHeight);

    /// <summary>
    /// 변형을 모두 적용한 뒤 <b>실제로 나오는</b> 화소 크기입니다. 회전 90°·270° 는 가로세로를
    /// 맞바꾸고, 수평보정은 안쪽 사각형으로 줄이며, 크롭은 그 위에서 잘립니다.
    /// </summary>
    /// <remarks>
    /// <para>
    /// 인화 판이 원본 파일의 화소 크기를 그대로 쓰면 세로로 돌린 사진에 <b>가로 칸</b>을 만들고,
    /// 그 칸에 세로 사진을 끼워 넣느라 눌러 버립니다. macOS 는 같은 자리에서
    /// <c>transformedPrintPackageSize(_:transform:)</c> 로 변형 뒤 크기를 씁니다.
    /// </para>
    /// <para>
    /// 여기서는 <see cref="TryStages"/> 를 그대로 씁니다 — 그 계산이 네이티브
    /// <c>image_transform.cpp</c> 의 floor/ceil·clamp 와 같은 수를 내므로, 인화 칸의 비율이
    /// 실제로 내보내지는 파일의 비율과 어긋나지 않습니다.
    /// </para>
    /// </remarks>
    /// <returns>변형을 적용할 수 없으면 <see langword="false"/> — 호출부가 원본 크기를 씁니다.</returns>
    public static bool TryDevelopedPixelSize(
        ImageTransformRecipe transform,
        uint sourceWidth,
        uint sourceHeight,
        out double width,
        out double height)
    {
        ArgumentNullException.ThrowIfNull(transform);
        width = 0.0;
        height = 0.0;
        if (!TryStages(transform, sourceWidth, sourceHeight, out TransformStages stages))
        {
            return false;
        }
        width = stages.CroppedWidth;
        height = stages.CroppedHeight;
        return true;
    }

    public static bool TryMapDisplayToRaw(
        ImageTransformRecipe transform,
        uint sourceWidth,
        uint sourceHeight,
        double displayX,
        double displayY,
        out double rawX,
        out double rawY)
    {
        rawX = 0.0;
        rawY = 0.0;
        if (!TryMapDisplayToSourcePixel(
                transform, sourceWidth, sourceHeight, displayX, displayY,
                out double sourceX, out double sourceY, out TransformStages stages))
        {
            return false;
        }
        rawX = Math.Clamp(sourceX / (stages.Width - 1.0), 0.0, 1.0);
        rawY = Math.Clamp(sourceY / (stages.Height - 1.0), 0.0, 1.0);
        return true;
    }

    /// <summary>
    /// <see cref="TryMapDisplayToRaw"/> 와 같지만, 화면 점이 원근 보정의 빈 곳이면 실패합니다.
    /// 스포이드처럼 "그 자리의 원본 화소" 가 필요한 곳이 씁니다 — 0…1 로 잘라 쓰면 빈 곳에서
    /// 가장자리 화소를 찍습니다(macOS <c>ImageTransform.sourceUnit(atDisplayUnit:)</c>).
    /// 화소 중심 규약이라 가장자리 화소의 바깥 반 화소까지는 원본입니다.
    /// </summary>
    public static bool TryMapDisplayToCoveredRaw(
        ImageTransformRecipe transform,
        uint sourceWidth,
        uint sourceHeight,
        double displayX,
        double displayY,
        out double rawX,
        out double rawY)
    {
        rawX = 0.0;
        rawY = 0.0;
        if (!TryMapDisplayToSourcePixel(
                transform, sourceWidth, sourceHeight, displayX, displayY,
                out double sourceX, out double sourceY, out TransformStages stages) ||
            sourceX < -0.5 || sourceY < -0.5 ||
            sourceX > stages.Width - 0.5 || sourceY > stages.Height - 0.5)
        {
            return false;
        }
        rawX = Math.Clamp(sourceX / (stages.Width - 1.0), 0.0, 1.0);
        rawY = Math.Clamp(sourceY / (stages.Height - 1.0), 0.0, 1.0);
        return true;
    }

    private static bool TryMapDisplayToSourcePixel(
        ImageTransformRecipe transform,
        uint sourceWidth,
        uint sourceHeight,
        double displayX,
        double displayY,
        out double sourceX,
        out double sourceY,
        out TransformStages stages)
    {
        ArgumentNullException.ThrowIfNull(transform);
        sourceX = 0.0;
        sourceY = 0.0;
        stages = default;
        if (!double.IsFinite(displayX) || !double.IsFinite(displayY) ||
            !TryStages(transform, sourceWidth, sourceHeight, out stages))
        {
            return false;
        }

        // 표시 정규 좌표 → 잘린 이미지의 화소 좌표.
        double x = Math.Clamp(displayX, 0.0, 1.0) * (stages.CroppedWidth - 1.0);
        double y = Math.Clamp(displayY, 0.0, 1.0) * (stages.CroppedHeight - 1.0);

        // crop 되돌리기: 잘라낸 왼쪽·위를 더하면 수평보정된 이미지의 좌표입니다.
        x += stages.CropLeft;
        y += stages.CropTop;

        if (stages.Straightened)
        {
            double theta = transform.StraightenAngle * Math.PI / 180.0;
            double cos = Math.Cos(theta);
            double sin = Math.Sin(theta);
            double dx = x - ((stages.StraightenedWidth - 1.0) * 0.5);
            double dy = y - ((stages.StraightenedHeight - 1.0) * 0.5);
            x = ((stages.CorrectedWidth - 1.0) * 0.5) + (dx * cos) + (dy * sin);
            y = ((stages.CorrectedHeight - 1.0) * 0.5) - (dx * sin) + (dy * cos);
        }

        // 원근 되돌리기: 네이티브 변환처럼 출력 화소 중심을 역호모그래피로 보냅니다.
        if (stages.Perspective is { } mapping &&
            PerspectiveGeometry.Apply(mapping.Inverse, mapping.OutputLeft + x + 0.5, mapping.OutputTop + y + 0.5)
                is { } oriented)
        {
            x = oriented.X - 0.5;
            y = oriented.Y - 0.5;
        }

        // orient 되돌리기. 네이티브와 같이 회전을 먼저 풀고 반전을 나중에 적용합니다.
        (sourceX, sourceY) = transform.Rotation switch
        {
            ImageRotation.Degrees90 => (y, stages.Height - 1.0 - x),
            ImageRotation.Degrees180 => (stages.Width - 1.0 - x, stages.Height - 1.0 - y),
            ImageRotation.Degrees270 => (stages.Width - 1.0 - y, x),
            _ => (x, y),
        };
        if (transform.FlipHorizontal)
        {
            sourceX = stages.Width - 1.0 - sourceX;
        }
        if (transform.FlipVertical)
        {
            sourceY = stages.Height - 1.0 - sourceY;
        }
        return double.IsFinite(sourceX) && double.IsFinite(sourceY);
    }

    /// <summary>
    /// 원본 파일 위의 한 점을 화면에 보이는 사진 위의 한 점으로 옮깁니다. macOS
    /// <c>ImageTransform.baseUnitToDisplay</c> 와 같은 방향이며,
    /// <see cref="TryMapDisplayToRaw"/> 의 정확한 역입니다.
    /// </summary>
    /// <remarks>
    /// macOS 는 두 방향을 모두 들고 있습니다 — 복제 도장이 <c>displayOffset(forCursorAt:)</c> 에서
    /// <c>cursorBase + offset</c> 을 다시 표시 좌표로 돌려놓아야 원 안에 보여 줄 소스 화소의
    /// 자리를 알 수 있기 때문입니다. 잘려 나간 자리는 0~1 <b>밖</b>의 값이 됩니다. macOS 도 자르지
    /// 않고 내며 호출부가 <c>imageFrame.contains</c> 로 거릅니다.
    /// </remarks>
    public static bool TryMapRawToDisplay(
        ImageTransformRecipe transform,
        uint sourceWidth,
        uint sourceHeight,
        double rawX,
        double rawY,
        out double displayX,
        out double displayY)
    {
        ArgumentNullException.ThrowIfNull(transform);
        displayX = 0.0;
        displayY = 0.0;
        if (!double.IsFinite(rawX) || !double.IsFinite(rawY) ||
            !TryStages(transform, sourceWidth, sourceHeight, out TransformStages stages))
        {
            return false;
        }

        double sourceX = Math.Clamp(rawX, 0.0, 1.0) * (stages.Width - 1.0);
        double sourceY = Math.Clamp(rawY, 0.0, 1.0) * (stages.Height - 1.0);
        // 역방향이 회전 → 수평반전 → 수직반전 순이므로 정방향은 그 반대입니다.
        if (transform.FlipVertical)
        {
            sourceY = stages.Height - 1.0 - sourceY;
        }
        if (transform.FlipHorizontal)
        {
            sourceX = stages.Width - 1.0 - sourceX;
        }

        (double x, double y) = transform.Rotation switch
        {
            ImageRotation.Degrees90 => (stages.Height - 1.0 - sourceY, sourceX),
            ImageRotation.Degrees180 =>
                (stages.Width - 1.0 - sourceX, stages.Height - 1.0 - sourceY),
            ImageRotation.Degrees270 => (sourceY, stages.Width - 1.0 - sourceX),
            _ => (sourceX, sourceY),
        };

        // 원근(정방향): 회전 뒤 화소 중심을 호모그래피로 보내 출력 사각형 기준 화소로.
        if (stages.Perspective is { } mapping &&
            PerspectiveGeometry.Apply(mapping.Forward, x + 0.5, y + 0.5) is { } corrected)
        {
            x = corrected.X - mapping.OutputLeft - 0.5;
            y = corrected.Y - mapping.OutputTop - 0.5;
        }

        if (stages.Straightened)
        {
            // 역방향 행렬 [[cos, sin], [−sin, cos]] 의 역은 [[cos, −sin], [sin, cos]] 입니다.
            double theta = transform.StraightenAngle * Math.PI / 180.0;
            double cos = Math.Cos(theta);
            double sin = Math.Sin(theta);
            double dx = x - ((stages.CorrectedWidth - 1.0) * 0.5);
            double dy = y - ((stages.CorrectedHeight - 1.0) * 0.5);
            x = ((stages.StraightenedWidth - 1.0) * 0.5) + (dx * cos) - (dy * sin);
            y = ((stages.StraightenedHeight - 1.0) * 0.5) + (dx * sin) + (dy * cos);
        }

        displayX = (x - stages.CropLeft) / (stages.CroppedWidth - 1.0);
        displayY = (y - stages.CropTop) / (stages.CroppedHeight - 1.0);
        return true;
    }

    /// <summary>
    /// orient → straighten → crop 각 단계의 크기입니다. 두 방향이 같은 것을 씁니다.
    /// </summary>
    private static bool TryStages(
        ImageTransformRecipe transform,
        uint sourceWidth,
        uint sourceHeight,
        out TransformStages stages)
    {
        stages = default;
        // 한 줄짜리 이미지는 정규 좌표를 만들 수 없고, 브러시로 칠할 것도 없습니다.
        if (sourceWidth < 2U || sourceHeight < 2U || !transform.IsValid)
        {
            return false;
        }

        double width = sourceWidth;
        double height = sourceHeight;
        bool swaps = transform.Rotation is ImageRotation.Degrees90 or ImageRotation.Degrees270;
        double orientedWidth = swaps ? height : width;
        double orientedHeight = swaps ? width : height;

        // 원근은 회전 뒤 크기에서 돌고, 수평보정은 원근의 출력(자르기 제한이면 안쪽 사각형)에서 돕니다.
        PerspectiveMapping? perspective = PerspectiveGeometry.Mapping(transform.Perspective, orientedWidth, orientedHeight);
        double correctedWidth = perspective?.OutputWidth ?? orientedWidth;
        double correctedHeight = perspective?.OutputHeight ?? orientedHeight;

        double straightenedWidth = correctedWidth;
        double straightenedHeight = correctedHeight;
        bool straightened = Math.Abs(transform.StraightenAngle) > StraightenThreshold &&
            correctedWidth > 1.0 && correctedHeight > 1.0;
        if (straightened)
        {
            (straightenedWidth, straightenedHeight) =
                StraightenedExtent(correctedWidth, correctedHeight, transform.StraightenAngle);
        }

        double cropLeft = 0.0;
        double cropTop = 0.0;
        double croppedWidth = straightenedWidth;
        double croppedHeight = straightenedHeight;
        if (transform.Crop is { } crop)
        {
            // 저장된 crop 은 Core Image 의 y-up 이고 화소 행은 y-down 입니다. 네이티브
            // `plan_image_transform_gather` 와 같은 여유·floor/ceil·clamp 를 그대로 씁니다.
            const double slack = 1.0e-6;
            double left = Math.Floor((crop.X * straightenedWidth) + slack);
            double right = Math.Ceiling(((crop.X + crop.Width) * straightenedWidth) - slack);
            double top = Math.Floor(((1.0 - crop.Y - crop.Height) * straightenedHeight) + slack);
            double bottom = Math.Ceiling(((1.0 - crop.Y) * straightenedHeight) - slack);
            cropLeft = Math.Min(left, straightenedWidth - 1.0);
            cropTop = Math.Min(top, straightenedHeight - 1.0);
            double clampedRight = Math.Clamp(right, cropLeft + 1.0, straightenedWidth);
            double clampedBottom = Math.Clamp(bottom, cropTop + 1.0, straightenedHeight);
            croppedWidth = clampedRight - cropLeft;
            croppedHeight = clampedBottom - cropTop;
        }
        if (croppedWidth < 2.0 || croppedHeight < 2.0)
        {
            return false;
        }

        stages = new TransformStages(
            width,
            height,
            orientedWidth,
            orientedHeight,
            perspective,
            correctedWidth,
            correctedHeight,
            straightened,
            straightenedWidth,
            straightenedHeight,
            cropLeft,
            cropTop,
            croppedWidth,
            croppedHeight);
        return true;
    }

    /// <summary>
    /// 수평보정 결과의 크기입니다. 네이티브 <c>straighten</c> 과 같은 식이며, 회전 뒤에도 원래
    /// 종횡비를 유지하는 가장 큰 사각형입니다.
    /// </summary>
    private static (double Width, double Height) StraightenedExtent(
        double width,
        double height,
        double degrees)
    {
        double theta = degrees * Math.PI / 180.0;
        double cosine = Math.Abs(Math.Cos(theta));
        double sine = Math.Abs(Math.Sin(theta));
        double outputHeight = Math.Min(
            width * height / ((width * cosine) + (height * sine)),
            height * height / ((width * sine) + (height * cosine)));
        double outputWidth = width / height * outputHeight;
        return (
            Math.Max(1.0, Math.Floor(outputWidth)),
            Math.Max(1.0, Math.Floor(outputHeight)));
    }
}
