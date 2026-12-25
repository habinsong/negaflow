using Microsoft.UI.Windowing;

namespace Negaflow.Shell;

internal static class WindowIcon
{
    public static void Apply(AppWindow appWindow)
    {
        // 패키지에는 Assets 안에, 빌드 폴더에는 실행 파일 옆에 있습니다.
        string? iconPath = new[] { "Assets", string.Empty }
            .Select(folder => Path.Combine(AppContext.BaseDirectory, folder, "Negaflow.ico"))
            .FirstOrDefault(File.Exists);
        if (iconPath is not null)
        {
            appWindow.SetIcon(iconPath);
        }
    }
}
