using Negaflow.Catalog;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent;

/// <summary>도구가 쓰는 이름. 화면 이름과 달리 언어·표기가 바뀌어도 그대로이고 macOS 와 같습니다.</summary>
internal static class AgentDevelopNames
{
    public static IReadOnlyList<(string Name, DevelopmentProcess Value)> Processes { get; } =
    [
        ("c41", DevelopmentProcess.C41),
        ("e6", DevelopmentProcess.E6),
        ("bw_negative", DevelopmentProcess.D76),
        ("bw_reversal", DevelopmentProcess.BlackAndWhiteReversal),
        ("digital_color", DevelopmentProcess.DigitalColor),
        ("digital_bw", DevelopmentProcess.DigitalBlackAndWhite),
    ];

    public static IReadOnlyList<(string Name, DevelopTarget Value)> Targets { get; } =
    [
        ("main", DevelopTarget.Main),
        ("print", DevelopTarget.Print),
        ("noritsu", DevelopTarget.Noritsu),
        ("sp-3000", DevelopTarget.Sp3000),
        ("f135", DevelopTarget.F135),
        ("hr", DevelopTarget.Hr),
        ("rescue", DevelopTarget.Rescue),
        .. DevelopTargets.CustomChoices.Select(choice => (choice.Id, choice.Target)),
    ];

    public static IReadOnlyList<(string Name, FilmEmulation Value)> FilmLooks { get; } =
        [.. Enum.GetValues<FilmEmulation>().Select(film => (FilmEmulationNames.Text(film), film))];

    public static IReadOnlyList<(string Name, FilmEmulationKind Value)> FilmLookKinds { get; } =
    [
        ("slide", FilmEmulationKind.Slide),
        ("negative", FilmEmulationKind.Negative),
        ("bw_negative", FilmEmulationKind.BlackAndWhiteNegative),
        ("bw_reversal", FilmEmulationKind.BlackAndWhiteReversal),
        ("motion_picture", FilmEmulationKind.MotionPicture),
    ];

    public static IReadOnlyList<(string Name, BaseEstimationMode Value)> BaseModes { get; } =
    [
        ("auto", BaseEstimationMode.Auto),
        ("manual", BaseEstimationMode.Manual),
        ("preset", BaseEstimationMode.Preset),
    ];

    public static IReadOnlyList<(string Name, FilmType Value)> FilmTypes { get; } =
    [
        ("colorNegative", FilmType.ColorNegative),
        ("colorPositive", FilmType.ColorPositive),
        ("bwNegative", FilmType.BlackAndWhiteNegative),
        ("bwPositive", FilmType.BlackAndWhitePositive),
    ];

    public static DevelopmentProcess Process(LibraryFrameSnapshot photo) =>
        DevelopProcesses.From(photo.Route.FilmType, photo.Route.IsDigitalSource);

    public static string Text(DevelopmentProcess process) => Name(Processes, process);

    public static string Text(DevelopTarget target) => Name(Targets, target);

    public static string Text(BaseEstimationMode mode) => Name(BaseModes, mode);

    public static string Name<T>(IReadOnlyList<(string Name, T Value)> choices, T value) where T : struct =>
        choices.First(choice => EqualityComparer<T>.Default.Equals(choice.Value, value)).Name;
}
