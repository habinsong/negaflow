using System.Runtime.InteropServices;
using Microsoft.Windows.ApplicationModel.Resources;

namespace Negaflow.Shell.Localization;

/// <summary>
/// 화면 문구를 냅니다. macOS <c>model.text(...)</c> 자리입니다.
/// </summary>
/// <remarks>
/// <para>
/// 언어는 <b>그 자리에서</b> 바뀝니다. macOS 는 <c>model.appLanguage</c> 가 바뀌면 모든
/// 문구가 다시 그려지므로, Windows 도 다시 시작하지 않고 따라가야 합니다.
/// </para>
/// <para>
/// 앞 판은 <c>ResourceLoader</c> 를 <c>static readonly</c> 로 한 번 만들어 두고 썼습니다.
/// 그 인스턴스는 만들어질 때의 언어 문맥을 그대로 들고 있어서,
/// <c>ApplicationLanguages.PrimaryLanguageOverride</c> 를 바꿔도 **다음 실행까지** 문구가
/// 그대로였습니다. 그래서 MRT Core 의 <see cref="ResourceManager"/> 와 갈아 끼울 수 있는
/// <see cref="ResourceContext"/> 로 바꿉니다
/// (learn.microsoft.com/windows/apps/windows-app-sdk/mrtcore/localize-strings —
/// <c>context.QualifierValues["Language"]</c>).
/// </para>
/// </remarks>
internal static class AppResources
{
    private static readonly ResourceManager Manager = new();
    private static readonly ResourceMap Map = Manager.MainResourceMap.GetSubtree("Resources");
    private static ResourceContext context = Manager.CreateResourceContext();

    /// <summary>지금 언어입니다. 빈 문자열은 시스템 언어입니다.</summary>
    public static string Language { get; private set; } = AppLanguages.System;

    /// <summary>화면에 실제로 나오는 언어. 시스템을 따르면 시스템 언어 가운데 앱이 가진 첫 언어입니다.</summary>
    public static string DisplayLanguage => Language.Length > 0
        ? Language
        : Windows.Globalization.ApplicationLanguages.Languages
            .Select(system => AppLanguages.All.FirstOrDefault(own =>
                own.Length > 0 && own.AsSpan(0, 2).Equals(system.AsSpan(0, 2), StringComparison.OrdinalIgnoreCase)))
            .FirstOrDefault(own => own is not null) ?? "en-US";

    /// <summary>언어가 바뀌었습니다. 열려 있는 화면은 문구를 다시 걸어야 합니다.</summary>
    public static event EventHandler? LanguageChanged;

    /// <summary>
    /// 문구가 나올 언어를 바꿉니다. 같은 언어면 아무 것도 하지 않습니다 — 화면을 다시
    /// 그리는 값이 없는데 다시 그리면 깜빡임만 남습니다.
    /// </summary>
    public static void SetLanguage(string? language)
    {
        string normalized = AppLanguages.Normalize(language);
        if (string.Equals(normalized, Language, StringComparison.Ordinal))
        {
            return;
        }

        ResourceContext next = Manager.CreateResourceContext();
        if (normalized.Length != 0)
        {
            next.QualifierValues["Language"] = normalized;
        }
        context = next;
        Language = normalized;
        LanguageChanged?.Invoke(null, EventArgs.Empty);
    }

    public static string Get(string key, string property)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(key);
        ArgumentException.ThrowIfNullOrWhiteSpace(property);
        string name = $"{key}/{property}";
        ResourceCandidate? candidate;
        try
        {
            candidate = Map.TryGetValue(name, context);
        }
        catch (Exception exception) when (exception is COMException or ArgumentException)
        {
            throw new InvalidOperationException(
                $"Missing localized resource: {key}.{property}",
                exception);
        }

        string value = candidate?.ValueAsString ?? string.Empty;
        if (string.IsNullOrEmpty(value))
        {
            throw new InvalidOperationException($"Missing localized resource: {key}.{property}");
        }

        return value;
    }

    public static string FormatInteger(string key, string property, int value) =>
        Get(key, property).Replace("%d", value.ToString(), StringComparison.Ordinal);

    /// <summary>
    /// macOS <c>String(format:)</c> 의 <c>%@</c> 자리를 앞에서부터 채웁니다. 정수 자리
    /// (<c>%d</c>)와 나누어 두는 이유는 macOS 문구가 두 표시를 구분해 쓰기 때문입니다 —
    /// 한 자리에 아무 값이나 넣으면 번역자가 어떤 값이 오는지 알 수 없습니다.
    /// </summary>
    public static string FormatText(string key, string property, params string[] values)
    {
        ArgumentNullException.ThrowIfNull(values);
        string result = Get(key, property);
        foreach (string value in values)
        {
            int marker = result.IndexOf("%@", StringComparison.Ordinal);
            if (marker < 0)
            {
                throw new InvalidOperationException(
                    $"Localized resource has fewer text markers than expected: {key}.{property}");
            }

            result = string.Concat(result.AsSpan(0, marker), value, result.AsSpan(marker + 2));
        }

        return result;
    }

    /// <summary>
    /// <c>%d</c> 하나와 <c>%@</c> 하나를 그 차례로 채웁니다 — macOS 의
    /// <c>text(.frameScanErrorFormat, i + 1, error.localizedDescription)</c> 자리입니다.
    /// </summary>
    /// <remarks>
    /// 두 표시가 섞인 문구는 <see cref="FormatInteger"/> 나 <see cref="FormatText"/> 하나로는
    /// 채울 수 없습니다. 부르는 쪽에서 손으로 이어 붙이면 자리마다 다르게 틀리므로 여기에
    /// 둡니다.
    /// </remarks>
    public static string FormatIntegerAndText(
        string key,
        string property,
        int number,
        string text)
    {
        string result = FormatInteger(key, property, number);
        int marker = result.IndexOf("%@", StringComparison.Ordinal);
        if (marker < 0)
        {
            throw new InvalidOperationException(
                $"Localized resource has no text marker: {key}.{property}");
        }
        return string.Concat(result.AsSpan(0, marker), text, result.AsSpan(marker + 2));
    }

    public static string FormatIntegers(
        string key,
        string property,
        params int[] values)
    {
        string result = Get(key, property);
        // macOS 문구는 차례를 바꾸는 언어를 위해 `%1$d` 처럼 자리를 적기도 합니다.
        if (result.Contains("%1$d", StringComparison.Ordinal))
        {
            for (int index = 0; index < values.Length; index++)
            {
                string positional = $"%{index + 1}$d";
                if (!result.Contains(positional, StringComparison.Ordinal))
                {
                    throw new InvalidOperationException(
                        $"Localized resource has fewer integer markers than expected: {key}.{property}");
                }
                result = result.Replace(positional, values[index].ToString(), StringComparison.Ordinal);
            }
            return result;
        }
        foreach (int value in values)
        {
            int marker = result.IndexOf("%d", StringComparison.Ordinal);
            if (marker < 0)
            {
                throw new InvalidOperationException(
                    $"Localized resource has fewer integer markers than expected: {key}.{property}");
            }

            result = result[..marker] + value + result[(marker + 2)..];
        }

        return result;
    }
}
