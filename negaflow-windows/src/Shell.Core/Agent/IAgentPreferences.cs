using Negaflow.Shell.Develop;
using Negaflow.Shell.Print;
using Negaflow.Shell.Storage;

namespace Negaflow.Shell.Agent;

/// <summary>화면과 함께 쓰는 설정. 바꾸면 내보내기·인화 패널이 따라옵니다.</summary>
public interface IAgentPreferences
{
    ShellPreferences Current { get; }

    void UpdateExport(Func<ExportSettings, ExportSettings> update);

    void UpdateQuickExport(Func<QuickExportSettings, QuickExportSettings> update);

    void UpdateRecipes(Func<ExportRecipeLibrary, ExportRecipeLibrary> update);

    void UpdateSoftProof(Func<SoftProofPreferences, SoftProofPreferences> update);

    void UpdatePrint(Func<PrintPreferences, PrintPreferences> update);

    void UpdateBackup(Func<LibraryBackupSettings, LibraryBackupSettings> update);

    IReadOnlyList<PrintLayoutTemplate> PrintTemplates { get; }

    /// <summary>지금 배치를 이름으로 담습니다. 이름이 겹치면 false 입니다.</summary>
    bool SavePrintTemplate(string name);

    bool DeletePrintTemplate(Guid id);
}

/// <summary>내보내기 한 번에 쓸 설정. 화면의 설정은 그대로 둡니다.</summary>
public sealed record AgentExportOrder(
    bool PrintLayout,
    bool Quick,
    ExportSettings Settings,
    QuickExportSettings QuickSettings,
    SoftProofPreferences SoftProof)
{
    public string Folder => Quick ? QuickSettings.FolderPath : Settings.FolderPath;

    /// <summary>화면의 지금 설정에 이번에만 쓸 값을 얹습니다.</summary>
    public static AgentExportOrder From(ShellPreferences current, bool printLayout, bool quick) =>
        new(printLayout, quick, current.ResolvedExport, current.ResolvedQuickExport, current.SoftProof);
}

/// <summary>화면의 내보내기 단추와 같은 일.</summary>
public interface IAgentExporter : IAgentJob
{
    /// <summary>지금 고른 사진을 내보내기 시작합니다. 끝나기를 기다리지 않습니다.</summary>
    void Start(AgentExportOrder order);

    /// <summary>실패한 것만 다시 냅니다. 다시 낼 것이 없으면 false 입니다.</summary>
    bool Retry();
}

/// <summary>스캔 패널이 하는 일.</summary>
public interface IAgentScanner : IAgentJob
{
    ScanSessionController? Session { get; }

    bool HasPreview { get; }

    /// <summary>스캔은 몇 분 걸립니다. 시작만 합니다.</summary>
    void Start(bool preview);

    /// <summary>프리뷰 그림에서 필름 프레임을 다시 찾습니다.</summary>
    void FindFrames();

    void FramesChanged();
}
