using Negaflow.Catalog;
using Negaflow.Shell.Develop;
using static Negaflow.Shell.UnitTests.TestAssert;

namespace Negaflow.Shell.UnitTests;

internal static class ToneCurveEditingTests
{
    public static void Run()
    {
        VerifyFirstPointKeepsBlackAndWhite();
        VerifyPressingBesideAPointMovesIt();
        VerifyTheDrawnCurveIsTheEngineCurve();
    }

    private static void VerifyFirstPointKeepsBlackAndWhite()
    {
        ToneCurveEditing editing = new();
        Check(!editing.TrySelectNearest(0.3, 0.25, 0.05), "an empty curve has no point to select there");
        Check(editing.Add(0.3, 0.25), "the first click adds a point");
        Check(
            editing.Points.SequenceEqual(
            [
                new PointCurvePoint(0.0, 0.0),
                new PointCurvePoint(0.3, 0.25),
                new PointCurvePoint(1.0, 1.0),
            ]) && editing.SelectedIndex == 1,
            "the first point joins the two endpoints, and is the one being dragged");
        Check(editing.Add(0.7, 0.8), "a second click adds a point");
        PointCurvePoint[] drawn = PointCurveShape.Sample(editing.Points, 101);
        Check(
            drawn[0].Y == 0.0 && drawn[100].Y == 1.0,
            "black and white stay where they were");

        ToneCurveEditing corner = new();
        Check(
            corner.TrySelectNearest(0.01, 0.02, 0.05) && corner.SelectedIndex == 0,
            "pressing the black corner of an empty curve grabs its endpoint");
    }

    /// <summary>macOS <c>testToneCurveClickBesideAnExistingPointMovesItInsteadOfStacking</c> 와 같은 값입니다.</summary>
    private static void VerifyPressingBesideAPointMovesIt()
    {
        ToneCurveEditing editing = new();
        Check(editing.Add(0.5, 0.5), "the middle point is added");
        Check(editing.Add(1.0, 0.2) && editing.SelectedIndex == 2, "pressing the right edge moves the white endpoint");
        Check(editing.Add(0.0, 0.3) && editing.SelectedIndex == 0, "pressing the left edge moves the black endpoint");
        Check(editing.Add(0.505, 0.9) && editing.SelectedIndex == 1, "pressing just beside a point moves that point");
        Check(
            editing.Points.SequenceEqual(
            [
                new PointCurvePoint(0.0, 0.3),
                new PointCurvePoint(0.5, 0.9),
                new PointCurvePoint(1.0, 0.2),
            ]),
            "no second point is stacked on the same input");
        Check(editing.Add(0.75, 0.6) && editing.SelectedIndex == 2 && editing.Points.Count == 4,
            "a free place still gets a new point");
    }

    /// <summary>
    /// 기대값은 <c>tests/fixtures/v1/point_curve_fixture.h</c> 의 RGB 커브를 따로 계산한 값입니다.
    /// 네이티브 시험이 같은 커브의 표를 같은 식으로 대조합니다.
    /// </summary>
    private static void VerifyTheDrawnCurveIsTheEngineCurve()
    {
        PointCurvePoint[] rgb =
        [
            new(0.0, 0.0),
            new(0.25, 0.18),
            new(0.5, 0.72),
            new(0.75, 0.86),
            new(1.0, 1.0),
        ];
        PointCurvePoint[] drawn = PointCurveShape.Sample(rgb, 9);
        double[] expected = [0.0, 0.0675, 0.18, 0.4525, 0.72, 0.815, 0.86, 0.93, 1.0];
        for (int index = 0; index < expected.Length; index++)
        {
            Check(
                Math.Abs(drawn[index].Y - expected[index]) < 1.0e-9,
                $"drawn curve value {index}: {drawn[index].Y} vs {expected[index]}");
        }

        PointCurvePoint[] turning = PointCurveShape.Sample(
            [new(0.0, 0.0), new(0.25, 0.45), new(0.5, 0.35), new(1.0, 1.0)],
            201);
        Check(
            turning.Where(point => point.X <= 0.5).Max(point => point.Y) <= 0.45 + 1.0e-12,
            "a curve that turns back does not overshoot its own point");
    }
}
