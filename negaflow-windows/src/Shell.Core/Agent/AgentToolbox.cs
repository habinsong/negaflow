using Negaflow.Interop;
using Negaflow.Shell.Agent.Tools;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent;

/// <summary>앱 화면이 넘겨주는 것들. 도구는 이 밖의 화면을 모릅니다.</summary>
public sealed record AgentSurroundings(
    LibraryHostService Library,
    IAgentWorkspace Workspace,
    IAgentPreferences Preferences,
    IAgentPresets Presets,
    IAgentExporter Exporter,
    IAgentScanner Scanner,
    IAgentImages Images,
    AgentRendering Rendering,
    AutoAdjustCoordinator AutoAdjust,
    GrainMendDetectCoordinator DefectDetection,
    ToneLimits ToneLimits,
    NegativeLimits NegativeLimits);

/// <summary>제어 통로에 거는 도구 열다섯 개.</summary>
public static class AgentToolbox
{
    public static AgentToolRouter Create(AgentSurroundings app, AgentPhotoIndex photos)
    {
        ArgumentNullException.ThrowIfNull(app);
        ArgumentNullException.ThrowIfNull(photos);
        LibraryHostService library = app.Library;
        AgentPhotoReport report = new(app.Rendering, app.Images);
        return new AgentToolRouter(
        [
            new AgentAppTool(library, photos, app.Workspace, app.Scanner, app.Exporter),
            new AgentLibraryBrowseTool(
                library, photos, app.Presets,
                () => app.Preferences.Current.ExportRecipes.Recipes, () => app.Preferences.PrintTemplates),
            new AgentLibraryEditTool(library, photos, app.Rendering, app.Workspace, app.Preferences),
            new AgentPhotoViewTool(photos, report, app.Images),
            new AgentDevelopOptionsTool(),
            new AgentDevelopGetTool(photos),
            new AgentDevelopSetTool(library, photos, app.Rendering, report),
            new AgentDevelopActionTool(
                library, photos, app.Rendering, report,
                new AgentAutoAdjust(library, app.AutoAdjust, app.ToneLimits), app.NegativeLimits, app.Presets),
            new AgentTransformTool(library, photos, app.Rendering, report, app.Images),
            new AgentLocalAdjustTool(library, photos, app.Rendering, report),
            new AgentGrainMendTool(
                library, photos, app.Rendering, new AgentDefectDetector(library, app.DefectDetection)),
            new AgentExportTool(photos, app.Preferences, app.Workspace, app.Exporter),
            new AgentPrintTool(photos, app.Preferences, app.Workspace, app.Exporter),
            new AgentScanTool(app.Scanner, app.Workspace),
            new AgentJobTool(app.Workspace, app.Rendering, app.Scanner, app.Exporter),
        ]);
    }
}
