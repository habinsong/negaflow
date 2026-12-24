using Microsoft.UI.Xaml.Data;
using Negaflow.Catalog;
using Negaflow.Shell.Localization;

namespace Negaflow.Shell.Views.Controls;

/// <summary>
/// 사진의 프로세스를 사용자 언어의 필름 종류 이름으로 바꿉니다. 이름을 한 곳에서만 만들어야 카드·필터·정보 패널이
/// 서로 다른 말을 쓰지 않습니다.
/// </summary>
public sealed partial class FilmTypeNameConverter : IValueConverter
{
    public object Convert(object value, Type targetType, object parameter, string language)
    {
        _ = targetType;
        _ = parameter;
        _ = language;
        return value switch
        {
            // 디지털 사진은 현상 경로만 포지티브 필름과 같을 뿐이라 필름 이름으로 부르지 않습니다.
            DevelopmentProcess.DigitalColor => AppResources.Get("filmTypeDigitalColor", "Text"),
            DevelopmentProcess.DigitalBlackAndWhite =>
                AppResources.Get("filmTypeDigitalBlackAndWhite", "Text"),
            DevelopmentProcess process => Name(DevelopRouteSelection.FromProcess(process).FilmType),
            _ => string.Empty,
        };
    }

    public object ConvertBack(object value, Type targetType, object parameter, string language) =>
        throw new NotSupportedException();

    public static string Name(FilmType filmType) => AppResources.Get(
        filmType switch
        {
            FilmType.ColorNegative => "filmTypeColorNegative",
            FilmType.ColorPositive => "filmTypeColorPositive",
            FilmType.BlackAndWhiteNegative => "filmTypeBlackAndWhiteNegative",
            FilmType.BlackAndWhitePositive => "filmTypeBlackAndWhitePositive",
            _ => "filmTypeColorNegative",
        },
        "Text");
}
