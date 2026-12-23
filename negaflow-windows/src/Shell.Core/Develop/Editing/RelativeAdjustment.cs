using Negaflow.Catalog;
using Negaflow.Interop;

namespace Negaflow.Shell.Develop;

/// <summary>고른 사진들을 같은 양만큼 함께 움직일 수 있는 값입니다. macOS <c>RelativeAdjustment</c>.</summary>
public enum RelativeAdjustmentKind
{
    Exposure,
    Density,
    Warmth,
    Tint,
}

/// <summary>
/// 붙여넣기는 값을 똑같이 맞추므로 한 장씩 잡아 둔 차이가 사라집니다. 여기서는 보고 있는 사진이
/// 움직인 만큼만 다른 사진에 더해 차이를 남깁니다. 입력 감마와 베이스는 사진의 해석을 바꾸는 값이라
/// 넣지 않습니다.
/// </summary>
public static class RelativeAdjustment
{
    public static double Value(LibraryFrameSnapshot frame, RelativeAdjustmentKind kind)
    {
        ArgumentNullException.ThrowIfNull(frame);
        return kind switch
        {
            RelativeAdjustmentKind.Exposure => frame.Tone.Exposure,
            RelativeAdjustmentKind.Density => frame.Tone.Density,
            RelativeAdjustmentKind.Warmth => frame.ColorModel.Warmth,
            _ => frame.ColorModel.Tint,
        };
    }

    /// <summary>
    /// 범위 안으로 자른 새 값입니다. 더하고 빼며 생긴 이진 소수의 끝자리 오차만 떼어 내고, 사진이
    /// 갖고 있던 소수 자리는 남깁니다.
    /// </summary>
    public static double Adjusted(double value, double delta, double limit) => Math.Clamp(
        Math.Round((value + delta) * 1e9, MidpointRounding.AwayFromZero) / 1e9, -limit, limit);

    internal static double Limit(RelativeAdjustmentKind kind, ToneLimits limits) => kind switch
    {
        RelativeAdjustmentKind.Exposure => limits.MaximumExposureStops,
        RelativeAdjustmentKind.Density => limits.MaximumToneControl,
        _ => ColorModelRecipe.MaximumWhiteBalance,
    };

    internal static LibraryFrameEdit Edit(
        LibraryFrameSnapshot frame,
        RelativeAdjustmentKind kind,
        double value) => kind switch
        {
            RelativeAdjustmentKind.Exposure =>
                new(frame.Tone with { Exposure = value }, frame.ManualBase),
            RelativeAdjustmentKind.Density =>
                new(frame.Tone with { Density = value }, frame.ManualBase),
            RelativeAdjustmentKind.Warmth =>
                new(frame.Tone, frame.ManualBase, ColorModel: frame.ColorModel with { Warmth = value }),
            _ =>
                new(frame.Tone, frame.ManualBase, ColorModel: frame.ColorModel with { Tint = value }),
        };
}

/// <summary>
/// 이어지는 끌기 한 번입니다. 사진마다 시작 값을 붙들고 있어서, 끄는 도중 범위 끝에 닿았다 돌아와도
/// 사진 사이의 차이가 그대로 돌아옵니다. macOS <c>RelativeAdjustmentGesture</c>.
/// </summary>
internal sealed class RelativeAdjustmentGesture(
    RelativeAdjustmentKind kind,
    IReadOnlyList<string> frameIds,
    IReadOnlyList<double> startValues)
{
    private IReadOnlyList<double> applied = startValues;
    private DateTime untilUtc;

    public IReadOnlyList<double> StartValues { get; } = startValues;

    /// <summary>되돌리기 한 칸으로 묶는 이름입니다. 끌기마다 다릅니다.</summary>
    public string Key { get; } = "selection:" + Guid.NewGuid().ToString("N");

    /// <summary>그사이 되돌리기나 다른 편집이 끼어 값이 달라졌으면 이어지지 않습니다.</summary>
    public bool Continues(
        RelativeAdjustmentKind next,
        IReadOnlyList<string> nextFrameIds,
        IReadOnlyList<double> current,
        DateTime utcNow) =>
        next == kind && utcNow < untilUtc &&
        nextFrameIds.SequenceEqual(frameIds, StringComparer.Ordinal) &&
        current.SequenceEqual(applied);

    public void Applied(IReadOnlyList<double> values, DateTime utcNow)
    {
        applied = values;
        untilUtc = utcNow.AddSeconds(FrameEditHistory.CoalesceSeconds);
    }
}
