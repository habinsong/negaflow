/// 외부 앱이 부른 일을 앱에서 확인받을 때의 문구. 대화창이 있으면 대화창이 자기 표로 묻는다.
enum AgentApprovalText: String {
    case title, allow
    case trashFiles = "trash_files", moveFiles = "move_files"
    case renameFolder = "rename_folder", removeFolder = "remove_folder"
    case removeFromLibrary = "remove_from_library"
    case deleteCollection = "delete_collection", deleteRoll = "delete_roll", deletePreset = "delete_preset"

    func text(_ language: AppLanguage) -> String {
        let index = switch language.resolved {
        case .system, .english: 0
        case .korean: 1
        case .japanese: 2
        case .simplifiedChinese: 3
        case .french: 4
        case .german: 5
        }
        return Self.table[self]?[index] ?? rawValue
    }

    private static let table: [AgentApprovalText: [String]] = [
        .title: ["Allow this action?", "이 작업을 허용할까요?", "この操作を許可しますか?", "允许此操作吗?", "Autoriser cette action ?", "Diese Aktion erlauben?"],
        .allow: ["Allow", "허용", "許可", "允许", "Autoriser", "Erlauben"],
        .trashFiles: [
            "Move originals to Trash", "원본을 휴지통으로 이동", "元ファイルをゴミ箱に入れる", "将原始文件移到废纸篓",
            "Placer les originaux dans la corbeille", "Originale in den Papierkorb legen",
        ],
        .moveFiles: ["Move original files", "원본 파일 이동", "元ファイルを移動", "移动原始文件", "Déplacer les originaux", "Originaldateien bewegen"],
        .renameFolder: ["Rename folder", "폴더 이름 변경", "フォルダ名を変更", "重命名文件夹", "Renommer le dossier", "Ordner umbenennen"],
        .removeFolder: [
            "Remove folder from library", "라이브러리에서 폴더 제거", "フォルダをライブラリから削除", "从图库中移除文件夹",
            "Retirer le dossier de la photothèque", "Ordner aus Mediathek entfernen",
        ],
        .removeFromLibrary: [
            "Remove from library", "라이브러리에서 제거", "ライブラリから削除", "从图库中移除", "Retirer de la photothèque", "Aus Mediathek entfernen",
        ],
        .deleteCollection: ["Delete collection", "컬렉션 삭제", "コレクションを削除", "删除收藏集", "Supprimer la collection", "Sammlung löschen"],
        .deleteRoll: ["Delete roll", "롤 삭제", "ロールを削除", "删除胶卷", "Supprimer la pellicule", "Film löschen"],
        .deletePreset: ["Delete preset", "프리셋 삭제", "プリセットを削除", "删除预设", "Supprimer un préréglage", "Vorgabe löschen"],
    ]
}
