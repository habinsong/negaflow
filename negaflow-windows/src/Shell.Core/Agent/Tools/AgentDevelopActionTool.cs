using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent.Tools;

/// <summary>자동 보정, 스포이드, 복사·붙여넣기, 스냅샷, 사용자 프리셋, 초기화.</summary>
internal sealed class AgentDevelopActionTool(
    LibraryHostService library,
    AgentPhotoIndex photos,
    AgentRendering rendering,
    AgentAutoAdjust automatic,
    NegativeLimits negativeLimits,
    IAgentPresets presets) : IAgentTool
{
    private enum Action
    {
        AutoTone, AutoWhiteBalance, ClearAutoTone, ClearAutoWhiteBalance, PickNeutral, PickFilmBase, CopySettings,
        SaveSnapshot, ApplySnapshot, SavePreset, ApplyPreset, DeletePreset, CalibrateRoll, Render, Reset,
    }

    private enum Scope { Base, Tone, Color, Detail, Geometry }

    private static readonly (string, Action)[] Actions =
    [
        ("auto_tone", Action.AutoTone), ("auto_white_balance", Action.AutoWhiteBalance),
        ("clear_auto_tone", Action.ClearAutoTone), ("clear_auto_white_balance", Action.ClearAutoWhiteBalance),
        ("pick_neutral", Action.PickNeutral), ("pick_film_base", Action.PickFilmBase),
        ("copy_settings", Action.CopySettings),
        ("save_snapshot", Action.SaveSnapshot), ("apply_snapshot", Action.ApplySnapshot),
        ("save_preset", Action.SavePreset), ("apply_preset", Action.ApplyPreset), ("delete_preset", Action.DeletePreset),
        ("calibrate_roll", Action.CalibrateRoll), ("render", Action.Render), ("reset", Action.Reset),
    ];

    private static readonly (string, Scope)[] Scopes =
        [.. Enum.GetValues<Scope>().Select(scope => (AgentJson.Name(scope), scope))];

    public string Name => "develop_action";

    public AgentToolEffect EffectOf(AgentArguments arguments) =>
        arguments.OptionalString("action") == "delete_preset" ? AgentToolEffect.Risky : AgentToolEffect.Change;

    public IReadOnlyList<LibraryFrameSnapshot> AffectedPhotos(AgentArguments arguments) =>
        arguments.Has("photos") ? photos.Resolve(arguments) : [];

    public async Task<AgentReply> RunAsync(AgentArguments arguments, CancellationToken cancellationToken)
    {
        Action action = arguments.Choice("action", Actions) ?? throw new AgentToolException("action is required");
        if (action == Action.DeletePreset)
        {
            return presets.Delete(Preset(arguments).Id)
                ? AgentReply.Done
                : throw new AgentToolException("the preset could not be deleted");
        }
        IReadOnlyList<LibraryFrameSnapshot> frames = photos.Resolve(arguments);
        switch (action)
        {
            case Action.AutoTone or Action.AutoWhiteBalance:
                foreach (LibraryFrameSnapshot frame in frames)
                {
                    await automatic.RunAsync(frame, Operation(action), cancellationToken);
                }
                break;
            case Action.ClearAutoTone or Action.ClearAutoWhiteBalance:
                foreach (LibraryFrameSnapshot frame in frames)
                {
                    automatic.Clear(frame, Operation(action));
                }
                break;
            case Action.PickNeutral or Action.PickFilmBase:
                LibraryFrameSnapshot photo = photos.One(arguments, "photos");
                (double X, double Y) point = arguments.Point("point") ?? throw new AgentToolException("point is required");
                (double X, double Y) source = AgentDevelopEdit.SourcePoint(photo, point) ??
                    throw new AgentToolException("point is outside the photo");
                await (action == Action.PickNeutral
                    ? automatic.PickNeutralAsync(photo, source, cancellationToken)
                    : automatic.PickFilmBaseAsync(photo, source, negativeLimits, cancellationToken));
                break;
            case Action.CopySettings:
                CopySettings(arguments, frames);
                break;
            case Action.SaveSnapshot:
                SaveSnapshot(arguments, frames);
                break;
            case Action.ApplySnapshot:
                ApplySnapshot(arguments.String("name"), frames);
                break;
            case Action.SavePreset:
                _ = presets.Save(photos.One(arguments, "photos"), arguments.String("name")) ??
                    throw new AgentToolException("the preset could not be saved");
                break;
            case Action.ApplyPreset:
                DevelopUserPreset preset = Preset(arguments);
                Edit(frames, (record, frame) => DevelopUserPresetStore.Apply(record, preset, frame));
                break;
            case Action.CalibrateRoll:
                foreach (LibraryFrameSnapshot frame in frames)
                {
                    _ = ChannelRangeRollCalibrator.Calibrate(library, frame.Id);
                }
                break;
            case Action.Reset:
                foreach (LibraryFrameSnapshot frame in frames)
                {
                    AgentDevelopEdit.Check(library.EditUndoable(
                        frame.Id, LibraryHostService.UndoActions.DevelopAdjustment,
                        DevelopInspectorResetter.ResetAllAdjustments(frame, DevelopInspectorResetter.NeutralPresetId)));
                }
                break;
        }
        bool isQueued = action is not (Action.SaveSnapshot or Action.SavePreset) &&
            await rendering.RenderAsync(frames, cancellationToken);
        LibraryFrameSnapshot[] current = rendering.Current(frames);
        return new AgentReply(AgentJson.Fields(
            ("photos", frames.Count),
            ("rendering", AgentJson.Flag(isQueued)),
            ("settings", current.Length == 1 ? AgentDevelopFields.Changes(current[0]) : null)));
    }

    private static AutoAdjustOperation Operation(Action action) =>
        action is Action.AutoTone or Action.ClearAutoTone ? AutoAdjustOperation.Tone : AutoAdjustOperation.WhiteBalance;

    private DevelopUserPreset Preset(AgentArguments arguments) => AgentPhotoIndex.Match(
        arguments.String("name"), presets.All, preset => preset.Id.ToString("D"), preset => preset.Name, "preset");

    /// <summary>기록을 직접 고치는 편집을 되돌리기 한 단계로 묶습니다.</summary>
    private void Edit(
        IReadOnlyList<LibraryFrameSnapshot> frames,
        Func<System.Text.Json.Nodes.JsonObject, LibraryFrameSnapshot, LibraryFrameWriteResult> change)
    {
        Dictionary<string, LibraryFrameSnapshot> byId = frames.ToDictionary(frame => frame.Id, StringComparer.Ordinal);
        AgentDevelopEdit.Check(library.EditFrameRecordsUndoable(
            [.. byId.Keys], LibraryHostService.UndoActions.DevelopAdjustment,
            (id, record) => change(record, byId[id])));
    }

    private void CopySettings(AgentArguments arguments, IReadOnlyList<LibraryFrameSnapshot> frames)
    {
        LibraryFrameSnapshot source = photos.One(arguments, "from");
        IReadOnlyList<Scope> chosen = arguments.Choices("scope", Scopes);
        DevelopSettingsPasteScope scope = chosen.Count == 0
            ? DevelopSettingsPasteScope.All
            : new DevelopSettingsPasteScope(
                Base: chosen.Contains(Scope.Base), Tone: chosen.Contains(Scope.Tone), Color: chosen.Contains(Scope.Color),
                Detail: chosen.Contains(Scope.Detail), Geometry: chosen.Contains(Scope.Geometry));
        Edit(frames, (record, frame) => DevelopSettingsTransfer.Paste(record, source, frame, scope));
    }

    private void SaveSnapshot(AgentArguments arguments, IReadOnlyList<LibraryFrameSnapshot> frames)
    {
        DateTimeOffset now = DateTimeOffset.UtcNow;
        foreach (LibraryFrameSnapshot frame in frames)
        {
            string name = arguments.OptionalString("name") ?? presets.NextSnapshotName(frame);
            AgentDevelopEdit.Check(library.EditFrameRecord(
                frame.Id, record => LibraryVersions.Capture(record, Guid.NewGuid().ToString("D"), name, now)));
        }
    }

    private void ApplySnapshot(string name, IReadOnlyList<LibraryFrameSnapshot> frames)
    {
        Dictionary<string, string> versions = new(StringComparer.Ordinal);
        foreach (LibraryFrameSnapshot frame in frames)
        {
            versions[frame.Id] = frame.Versions.LastOrDefault(version => version.Name == name)?.Id ??
                throw new AgentToolException($"{AgentPhotoIndex.Reference(frame.Id)} has no snapshot {name}");
        }
        Edit(frames, (record, frame) => LibraryVersions.Restore(record, versions[frame.Id]));
    }
}
