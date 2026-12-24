namespace Negaflow.Shell.Agent;

/// <summary>
/// 외부 앱이 부른 일을 앱에서 확인받을 때의 문구. 대화창이 있으면 대화창이 자기 표로 묻습니다.
/// </summary>
public static class AgentApprovalText
{
    public const string Title = "title";
    public const string Allow = "allow";

    private static readonly string[] Languages = ["en-US", "ko-KR", "ja-JP", "zh-Hans", "fr-FR", "de-DE"];

    private static readonly Dictionary<string, string[]> Table = new(StringComparer.Ordinal)
    {
        [Title] = ["Allow this action?", "이 작업을 허용할까요?", "この操作を許可しますか?", "允许此操作吗?", "Autoriser cette action ?", "Diese Aktion erlauben?"],
        [Allow] = ["Allow", "허용", "許可", "允许", "Autoriser", "Erlauben"],
        ["trash_files"] = [
            "Move originals to Recycle Bin", "원본을 휴지통으로 이동", "元ファイルをごみ箱に入れる", "将原始文件移到回收站",
            "Placer les originaux dans la corbeille", "Originale in den Papierkorb legen",
        ],
        ["move_files"] = ["Move original files", "원본 파일 이동", "元ファイルを移動", "移动原始文件", "Déplacer les originaux", "Originaldateien verschieben"],
        ["rename_folder"] = ["Rename folder", "폴더 이름 변경", "フォルダ名を変更", "重命名文件夹", "Renommer le dossier", "Ordner umbenennen"],
        ["remove_folder"] = [
            "Remove folder from library", "라이브러리에서 폴더 제거", "フォルダをライブラリから削除", "从图库中移除文件夹",
            "Retirer le dossier de la photothèque", "Ordner aus Bibliothek entfernen",
        ],
        ["remove_from_library"] = [
            "Remove from library", "라이브러리에서 제거", "ライブラリから削除", "从图库中移除", "Retirer de la photothèque", "Aus Bibliothek entfernen",
        ],
        ["delete_collection"] = ["Delete collection", "컬렉션 삭제", "コレクションを削除", "删除收藏集", "Supprimer la collection", "Sammlung löschen"],
        ["delete_roll"] = ["Delete roll", "롤 삭제", "ロールを削除", "删除胶卷", "Supprimer la pellicule", "Film löschen"],
        ["delete_preset"] = ["Delete preset", "프리셋 삭제", "プリセットを削除", "删除预设", "Supprimer un préréglage", "Vorgabe löschen"],
    };

    /// <summary>표에 없는 동작은 이름을 그대로 씁니다.</summary>
    public static string Text(string key, string language)
    {
        int index = Array.FindIndex(Languages, item =>
            string.Equals(item, language, StringComparison.OrdinalIgnoreCase));
        return Table.TryGetValue(key, out string[]? texts) ? texts[Math.Max(index, 0)] : key;
    }
}
