namespace Negaflow.Shell.Views.Library.Collections;

/// <summary>목록 한 줄입니다. 이름을 한 곳에서만 만들어야 줄마다 말이 달라지지 않습니다.</summary>
internal sealed record LibraryCollectionRow(
    string? Id,
    string Name,
    string CountText,
    string Glyph,
    bool IsStoredSearch = false,
    bool IsGroupLabel = false)
{
    /// <summary>목록 항목의 접근성 이름이 됩니다. 내레이터가 이 글자를 읽습니다.</summary>
    public override string ToString() => Name;
}
