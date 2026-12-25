using System.Globalization;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Diagnostics;
using Negaflow.Shell.Localization;
using Negaflow.Shell.Print;
using Negaflow.Shell.Storage;
using Negaflow.Shell.Views;

namespace Negaflow.Shell.Agent;

/// <summary>세 작업 화면의 탭·선택·목록.</summary>
internal sealed class AgentWorkspace(
    WorkspaceShellView shell,
    WorkspacePresentationState state,
    LibraryHostService library) : IAgentWorkspace
{
    public WorkspaceModule Tab
    {
        get => state.Current.SelectedWorkspace;
        set => state.SelectWorkspace(value);
    }

    public bool IsLibraryReady => library.State == LibraryHostState.Open;

    public bool HasScanner => shell.ScannerSession.Session?.SelectedDevice is not null;

    public bool DevelopsImports => state.Current.DevelopsImportsAutomatically;

    public string Message => AppStatusMessage.Shared.Message;

    public string? Error =>
        AppErrorLog.Shared.Latest?.Message is { } error && error == Message ? error : null;

    public void Select(IReadOnlyList<string> frameIds) => shell.SelectPhotos(frameIds);

    public IReadOnlyList<string> Shown =>
    [
        .. (Tab == WorkspaceModule.Library
            ? shell.LibraryWorkspace.projection.Shown
            : FilmstripPresentation.Project(library, state)).Select(item => item.Id),
    ];

    public void FramesChanged() => shell.ReloadPhotos();

    public bool Undo(bool redo) => shell.LibraryWorkspace.actions.Undo(redo);
}

/// <summary>현상 화면이 들고 있는 사용자 프리셋.</summary>
internal sealed class AgentPresets(WorkspaceShellView shell) : IAgentPresets
{
    private DevelopPanelState Panel => shell.DevelopWorkspace.panel ??
        throw new AgentToolException("the develop tab is not ready");

    public IReadOnlyList<DevelopUserPreset> All => Panel.UserPresets;

    public DevelopUserPreset? Save(LibraryFrameSnapshot photo, string name) => Panel.SaveUserPreset(photo, name);

    public bool Delete(Guid id) => Panel.DeleteUserPreset(id);

    public string NextSnapshotName(LibraryFrameSnapshot photo) => string.Format(
        CultureInfo.CurrentCulture,
        AppResources.Get("developSnapshotNameFormat", "Value"),
        photo.Versions.Count + 1);
}

/// <summary>화면과 함께 쓰는 설정. 인화 화면은 설정이 바뀐 것을 스스로 알지 못해 직접 맞춥니다.</summary>
internal sealed class AgentPreferences(
    WorkspaceShellView shell,
    WorkspacePresentationState state) : IAgentPreferences
{
    public ShellPreferences Current => state.Current;

    public void UpdateExport(Func<ExportSettings, ExportSettings> update) => state.UpdateExport(update);

    public void UpdateQuickExport(Func<QuickExportSettings, QuickExportSettings> update) =>
        state.UpdateQuickExport(update);

    public void UpdateRecipes(Func<ExportRecipeLibrary, ExportRecipeLibrary> update) =>
        state.UpdateExportRecipes(update);

    public void UpdateSoftProof(Func<SoftProofPreferences, SoftProofPreferences> update) =>
        state.UpdateSoftProof(update);

    public void UpdateBackup(Func<LibraryBackupSettings, LibraryBackupSettings> update) => state.UpdateBackup(update);

    public void UpdatePrint(Func<PrintPreferences, PrintPreferences> update)
    {
        state.UpdatePrint(update);
        shell.PrintWorkspace.RefreshPrintSettings();
    }

    public IReadOnlyList<PrintLayoutTemplate> PrintTemplates => shell.PrintWorkspace.LayoutTemplates.Templates;

    public bool SavePrintTemplate(string name)
    {
        PrintLayoutTemplate? saved = shell.PrintWorkspace.LayoutTemplates.Add(
            name, PrintLayoutTemplateSettings.From(state.Current.Print));
        shell.PrintWorkspace.RefreshPrintSettings();
        return saved is not null;
    }

    public bool DeletePrintTemplate(Guid id)
    {
        bool deleted = shell.PrintWorkspace.LayoutTemplates.Delete(id);
        shell.PrintWorkspace.RefreshPrintSettings();
        return deleted;
    }
}
