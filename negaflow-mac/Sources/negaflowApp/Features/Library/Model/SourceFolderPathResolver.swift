import Foundation

/// 사진이 든 폴더의 정규화된 경로를 구한다. 심볼릭 링크를 풀려면 파일 시스템을 읽어야 하므로,
/// 사진 목록을 한 번 훑는 동안 같은 폴더는 한 번만 푼다. 훑을 때마다 새로 만들어 링크가 바뀌어도
/// 옛 값을 쓰지 않는다.
@MainActor
struct SourceFolderPathResolver {
    private var paths: [String: String] = [:]

    mutating func path(for frame: ScanFrame) -> String {
        let folder = frame.sourceFolderPath
        if let path = paths[folder] { return path }
        let path = LibraryPresentation.normalizedFolderPath(LibraryPresentation.folderURL(for: frame))
        paths[folder] = path
        return path
    }
}
