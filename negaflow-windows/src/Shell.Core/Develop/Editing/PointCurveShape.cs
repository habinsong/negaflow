using Negaflow.Catalog;

namespace Negaflow.Shell.Develop;

/// <summary>
/// 화면에 그리는 포인트 커브입니다. 엔진(<c>imaging/point_curve.cpp</c>)과 같은 단조 3차 Hermite 를
/// 써서, 보이는 곡선과 사진에 걸리는 곡선이 같습니다.
/// </summary>
public static class PointCurveShape
{
    private const double EndpointEpsilon = 1.0e-6;
    private const double MinimumSpacing = 1.0e-9;

    /// <summary>입력 0…1 을 고르게 나눈 <paramref name="count"/> 점의 곡선 값입니다.</summary>
    public static PointCurvePoint[] Sample(IReadOnlyList<PointCurvePoint> points, int count)
    {
        ArgumentNullException.ThrowIfNull(points);
        ArgumentOutOfRangeException.ThrowIfLessThan(count, 2);

        List<PointCurvePoint> knots = Normalize(points);
        double[] tangents = Tangents(knots);
        PointCurvePoint[] samples = new PointCurvePoint[count];
        for (int index = 0; index < count; index++)
        {
            double x = index / (double)(count - 1);
            samples[index] = new PointCurvePoint(
                x,
                Math.Clamp(Evaluate(x, knots, tangents), 0.0, 1.0));
        }
        return samples;
    }

    private static List<PointCurvePoint> Normalize(IReadOnlyList<PointCurvePoint> points)
    {
        if (points.Count == 0)
        {
            return [new PointCurvePoint(0.0, 0.0), new PointCurvePoint(1.0, 1.0)];
        }

        List<PointCurvePoint> knots = [.. points.OrderBy(point => point.X)];
        if (knots[0].X > EndpointEpsilon)
        {
            knots.Insert(0, new PointCurvePoint(0.0, knots[0].Y));
        }
        if (knots[^1].X < 1.0 - EndpointEpsilon)
        {
            knots.Add(new PointCurvePoint(1.0, knots[^1].Y));
        }
        return knots;
    }

    /// <summary>Fritsch–Carlson 단조 접선입니다. 기울기의 부호가 바뀌는 점(극값)은 평평합니다.</summary>
    private static double[] Tangents(List<PointCurvePoint> knots)
    {
        double[] slopes = new double[knots.Count - 1];
        for (int index = 0; index < slopes.Length; index++)
        {
            slopes[index] = (knots[index + 1].Y - knots[index].Y) /
                Math.Max(knots[index + 1].X - knots[index].X, MinimumSpacing);
        }

        double[] tangents = new double[knots.Count];
        tangents[0] = slopes[0];
        tangents[^1] = slopes[^1];
        for (int index = 1; index < slopes.Length; index++)
        {
            tangents[index] = slopes[index - 1] * slopes[index] <= 0.0
                ? 0.0
                : (slopes[index - 1] + slopes[index]) * 0.5;
        }
        for (int index = 0; index < slopes.Length; index++)
        {
            if (Math.Abs(slopes[index]) < 1.0e-12)
            {
                tangents[index] = 0.0;
                tangents[index + 1] = 0.0;
                continue;
            }
            double a = tangents[index] / slopes[index];
            double b = tangents[index + 1] / slopes[index];
            double squaredMagnitude = (a * a) + (b * b);
            if (squaredMagnitude > 9.0)
            {
                double scale = 3.0 / Math.Sqrt(squaredMagnitude);
                tangents[index] = scale * a * slopes[index];
                tangents[index + 1] = scale * b * slopes[index];
            }
        }
        return tangents;
    }

    private static double Evaluate(double x, List<PointCurvePoint> knots, double[] tangents)
    {
        if (x <= knots[0].X)
        {
            return knots[0].Y;
        }
        if (x >= knots[^1].X)
        {
            return knots[^1].Y;
        }

        int interval = 0;
        while (interval + 1 < knots.Count && x > knots[interval + 1].X)
        {
            interval++;
        }
        double width = Math.Max(knots[interval + 1].X - knots[interval].X, MinimumSpacing);
        double t = (x - knots[interval].X) / width;
        double t2 = t * t;
        double t3 = t2 * t;
        return (((2.0 * t3) - (3.0 * t2) + 1.0) * knots[interval].Y) +
            ((t3 - (2.0 * t2) + t) * width * tangents[interval]) +
            (((-2.0 * t3) + (3.0 * t2)) * knots[interval + 1].Y) +
            ((t3 - t2) * width * tangents[interval + 1]);
    }
}
