using Negaflow.Catalog;

namespace Negaflow.Shell.Develop;

public enum ToneCurveChannel
{
    Rgb,
    Red,
    Green,
    Blue,
}

/// <summary>
/// UI 독립적인 Point Curve 편집 규칙입니다. Canvas와 키보드가 같은 0...1 좌표·점 간격
/// 제약을 사용하도록 분리해, 화면 코드가 recipe mutation을 직접 소유하지 않게 합니다.
/// </summary>
public sealed class ToneCurveEditing
{
    private const double EndpointEpsilon = 1.0e-9;
    private const double MinimumUiSpacing = 0.01;

    private PointCurveRecipe curves = PointCurveRecipe.Identity;

    public ToneCurveChannel Channel { get; private set; }

    public int SelectedIndex { get; private set; } = -1;

    public PointCurveRecipe Curves => curves;

    public IReadOnlyList<PointCurvePoint> Points => GetPoints(Channel);

    public void SetCurves(PointCurveRecipe value)
    {
        ArgumentNullException.ThrowIfNull(value);
        curves = value;
        SelectedIndex = -1;
    }

    public void SetChannel(ToneCurveChannel value)
    {
        Channel = value;
        SelectedIndex = -1;
    }

    public bool TrySelectNearest(double x, double y, double hitRadius)
    {
        EnsureEditable();
        int candidate = -1;
        double bestDistanceSquared = hitRadius * hitRadius;
        for (int index = 0; index < Points.Count; index++)
        {
            PointCurvePoint point = Points[index];
            double distanceSquared = ((point.X - x) * (point.X - x)) +
                ((point.Y - y) * (point.Y - y));
            if (distanceSquared <= bestDistanceSquared)
            {
                candidate = index;
                bestDistanceSquared = distanceSquared;
            }
        }

        SelectedIndex = candidate;
        return candidate >= 0;
    }

    public bool Add(double x, double y)
    {
        EnsureEditable();
        // 이미 있는 점과 가로로 붙은 자리는 그 점을 누른 높이로 옮깁니다. 양 끝을 누르면 끝점이 움직입니다.
        // macOS `ToneCurvePointEditing.place` 와 같습니다.
        int near = 0;
        for (int index = 1; index < Points.Count; index++)
        {
            if (Math.Abs(Points[index].X - x) < Math.Abs(Points[near].X - x))
            {
                near = index;
            }
        }
        if (Math.Abs(Points[near].X - x) < MinimumUiSpacing)
        {
            SelectedIndex = near;
            return UpdateSelected(Points[near].X, y);
        }
        if (Points.Count >= PointCurveRecipe.MaximumPointsPerChannel)
        {
            return false;
        }

        List<PointCurvePoint> updated = Points.ToList();
        int insertionIndex = updated.FindIndex(point => point.X > x);
        if (insertionIndex < 0)
        {
            insertionIndex = updated.Count;
        }

        double minimumX = insertionIndex == 0
            ? 0.0
            : updated[insertionIndex - 1].X + MinimumUiSpacing;
        double maximumX = insertionIndex == updated.Count
            ? 1.0
            : updated[insertionIndex].X - MinimumUiSpacing;
        if (minimumX > maximumX)
        {
            return false;
        }

        updated.Insert(insertionIndex, new PointCurvePoint(
            Math.Clamp(x, minimumX, maximumX),
            Math.Clamp(y, 0.0, 1.0)));
        SetPoints(updated, insertionIndex);
        return true;
    }

    public bool UpdateSelected(double x, double y)
    {
        if (SelectedIndex < 0 || SelectedIndex >= Points.Count)
        {
            return false;
        }

        List<PointCurvePoint> updated = Points.ToList();
        PointCurvePoint selected = updated[SelectedIndex];
        double resolvedX = selected.X;
        if (selected.X > EndpointEpsilon && selected.X < 1.0 - EndpointEpsilon)
        {
            double minimumX = SelectedIndex == 0
                ? 0.0
                : updated[SelectedIndex - 1].X + MinimumUiSpacing;
            double maximumX = SelectedIndex == updated.Count - 1
                ? 1.0
                : updated[SelectedIndex + 1].X - MinimumUiSpacing;
            // Catalog accepts the native 1e-9 spacing; a pre-existing dense curve
            // has no valid 1% UI drag interval, so preserve its x rather than throw.
            if (minimumX <= maximumX)
            {
                resolvedX = Math.Clamp(x, minimumX, maximumX);
            }
        }
        updated[SelectedIndex] = new PointCurvePoint(resolvedX, Math.Clamp(y, 0.0, 1.0));
        SetPoints(updated, SelectedIndex);
        return true;
    }

    public bool NudgeSelected(bool horizontal, bool increase, bool coarse)
    {
        if (SelectedIndex < 0 || SelectedIndex >= Points.Count)
        {
            return false;
        }

        PointCurvePoint selected = Points[SelectedIndex];
        double delta = coarse ? 0.05 : 0.01;
        return UpdateSelected(
            horizontal ? selected.X + (increase ? delta : -delta) : selected.X,
            horizontal ? selected.Y : selected.Y + (increase ? delta : -delta));
    }

    public bool DeleteSelected()
    {
        if (SelectedIndex < 0 || SelectedIndex >= Points.Count)
        {
            return false;
        }

        PointCurvePoint selected = Points[SelectedIndex];
        if (selected.X <= EndpointEpsilon || selected.X >= 1.0 - EndpointEpsilon)
        {
            return false;
        }

        List<PointCurvePoint> updated = Points.ToList();
        updated.RemoveAt(SelectedIndex);
        SetPoints(updated, Math.Min(SelectedIndex, updated.Count - 1));
        return true;
    }

    public void ResetChannel()
    {
        SetPoints([], -1);
    }

    /// <summary>
    /// 빈 채널은 양 끝점에서 시작합니다(macOS <c>CurveCanvas.ensureEditable</c>).
    /// </summary>
    /// <remarks>
    /// 엔진은 끝점이 없으면 첫 점과 마지막 점의 값을 그대로 연장합니다. 끝점 없이 찍은 점 하나는 아무
    /// 효과가 없고, 두 번째 점을 찍는 순간 검정이 첫 점 높이까지 들렸습니다.
    /// </remarks>
    private void EnsureEditable()
    {
        if (Points.Count == 0)
        {
            SetPoints([new PointCurvePoint(0.0, 0.0), new PointCurvePoint(1.0, 1.0)], -1);
        }
    }

    private IReadOnlyList<PointCurvePoint> GetPoints(ToneCurveChannel channel) => channel switch
    {
        ToneCurveChannel.Rgb => curves.Rgb,
        ToneCurveChannel.Red => curves.Red,
        ToneCurveChannel.Green => curves.Green,
        ToneCurveChannel.Blue => curves.Blue,
        _ => throw new ArgumentOutOfRangeException(nameof(channel)),
    };

    private void SetPoints(IReadOnlyList<PointCurvePoint> points, int selectedIndex)
    {
        PointCurvePoint[] ordered = points.OrderBy(point => point.X).ToArray();
        curves = Channel switch
        {
            ToneCurveChannel.Rgb => curves with { Rgb = ordered },
            ToneCurveChannel.Red => curves with { Red = ordered },
            ToneCurveChannel.Green => curves with { Green = ordered },
            ToneCurveChannel.Blue => curves with { Blue = ordered },
            _ => throw new ArgumentOutOfRangeException(),
        };
        SelectedIndex = selectedIndex;
    }
}
