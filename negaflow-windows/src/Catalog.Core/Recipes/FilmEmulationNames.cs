namespace Negaflow.Catalog;

/// <summary>
/// 카탈로그에 적히는 필름 룩 이름입니다. 화면 이름과 달리 언어가 바뀌어도 그대로입니다.
/// </summary>
public static class FilmEmulationNames
{
    public static string Text(FilmEmulation value) => DevelopRouteJsonNames.FormatFilmEmulation(value);

    public static bool TryParse(string text, out FilmEmulation value) =>
        DevelopRouteJsonNames.TryParseFilmEmulation(text, out value);
}
