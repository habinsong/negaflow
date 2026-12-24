using System.Text.Json;
using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Library;
using Negaflow.Shell.Print;
using Negaflow.Shell.Shortcuts;
using static Negaflow.Shell.UnitTests.DevelopTestResults;
using static Negaflow.Shell.UnitTests.TestAssert;
using static Negaflow.Shell.UnitTests.TestFrameFactory;

namespace Negaflow.Shell.UnitTests;

internal static class Program
{
    private static int Main(string[] args)
    {
        if (args is ["--memory-regression-only"])
        {
            if (OperatingSystem.IsWindows())
            {
                Check(NativeIsPresent, "memory regression mode requires the native engine on Windows");
                if (!NativeIsPresent) { return Report("memory_regression_tests"); }
            }
            ThumbnailMemoryTests.Run();
            ThumbnailLifecycleTests.Run();
            ThumbnailCacheRegressionTests.Run();
            FrameResidencyTests.Run();
            FrameCacheEngineLimitsTests.Run();
            return Report("memory_regression_tests");
        }
        if (args is ["--agent-only"])
        {
            Negaflow.Shell.UnitTests.Agent.AgentControlTests.Run();
            return Report("agent_tests");
        }
        if (args is ["--custom-targets-only"])
        {
            CustomTargetTests.Run();
            DevelopTargetTests.Run();
            ResourceFileTests.Run();
            return Report("custom_target_tests");
        }
        if (args is ["--preview-thumbnail-only"])
        {
            DevelopRouteRestoreTests.Run();
            ThumbnailLifecycleTests.Run();
            ThumbnailCacheRegressionTests.Run();
            PreviewRouteDeliveryTests.Run();
            PreviewSettleTests.Run();
            PreviewOrderingTests.Run();
            return Report("preview_thumbnail_tests");
        }
        if (args is ["--input-workflow-only"])
        {
            InputWorkflowRegressionTests.Run();
            InputWorkflowRouteTests.Run();
            ExportArtifactSafetyTests.Run();
            PrintOutputTests.Run();
            ExportUniqueDestinationTests.Run();
            ExportBatchTests.Run();
            ExportRetryTests.Run();
            PrintOutputProfileTests.Run();
            PrintCompositionTests.Run();
            PrintCustomPackageTests.Run();
            PrintPreviewResolutionTests.Run();
            ScanProgressTests.Run();
            ScannerMenuStateTests.Run();
            ScanRotationDefaultTests.Run();
            return Report("input_workflow_tests");
        }
        if (args is ["--auto-input-only"])
        {
            AutoAdjustInputTests.Run();
            return Report("auto_input_tests");
        }
        if (args is ["--input-gamma-only"])
        {
            SliderPointerSessionTests.Run();
            InputGammaWorkflowTests.Run();
            PasteScopeSummaryTests.Run();
            return Report("shell_input_gamma_tests");
        }
        if (args is ["--defect-source-identity-only"])
        {
            DefectSourceIdentityTests.Run();
            return Report("shell_defect_source_identity_tests");
        }
        if (ShellDiagnostics.TryRun(args, out int diagnosticExitCode))
        {
            return diagnosticExitCode;
        }
        DevelopRouteRestoreTests.Run();
        ThumbnailLifecycleTests.Run();
        BackgroundThreadPriorityTests.Run();
        ThumbnailCacheRegressionTests.Run();
        PreviewRouteDeliveryTests.Run();
        PreviewSettleTests.Run();
        LibraryFrameProjectionCacheTests.Run();
        InputWorkflowRegressionTests.Run();
        InputWorkflowRouteTests.Run();
        ExportArtifactSafetyTests.Run();
        InputGammaWorkflowTests.Run();
        SliderPointerSessionTests.Run();
        AutoAdjustInputTests.Run();
        ResourceFileTests.Run();
        LocalizedTextTests.Run();
        ThemeDictionaryTests.Run();
        ShellPreferencesTests.Run();
        LibraryBrowsingTests.Run();
        ScanProgressTests.Run();
        ExportConfigurationTests.Run();
        PrintCustomPackageTests.Run();
        CropAndLookTests.Run();
        PerspectiveTests.Run();
        CropOverlayZoomTests.Run();
        GrainMendRecipeTests.Run();
        CloneStampOverlayTests.Run();
        DevelopRequestFactoryTests.Run();
        // 시험 기록을 사용자의 진단 파일과 섞지 않습니다.
        Negaflow.Shell.ScannerDiagnosticsLog.RedirectedLogDirectory =
            Path.Combine(Path.GetTempPath(), "negaflow-test-logs");
        ScannerPluginTests.Run();
        ScannerPluginCancelTests.Run();
        ScannerPluginInfraredTests.Run();
        DefectSourceIdentityTests.Run();
        TestAssert.RunIfNativeIsPresent(InfraredRecipeTests.Run, nameof(InfraredRecipeTests));
        TestAssert.RunIfNativeIsPresent(InfraredSessionLifecycleTests.Run, nameof(InfraredSessionLifecycleTests));
        InfraredSelectionTriggerTests.Run();
        InfraredLateImportTests.Run();
        InfraredCleanCoordinatorTests.Run();
        TestAssert.RunIfNativeIsPresent(ScannerInfraredPublicationTests.Run, nameof(ScannerInfraredPublicationTests));
        DevelopCoordinatorTests.Run();
        LibraryDocumentTests.Run();
        SourceMoveTests.Run();
        SourceRelinkDefectTests.Run();
        VirtualCopyDefectReviewTests.Run();
        DefectTerminationTests.Run();
        LibraryCatalogMaintenanceTests.Run();
        LibraryDefectRecordRecoveryTests.Run();
        AppStatusMessageTests.Run();
        ForegroundRenderGateTests.Run();
        RemovedDefectSidecarTests.Run();
        Negaflow.Shell.UnitTests.Defects.ColdExportDefectCoverageTests.Run();
        Negaflow.Shell.UnitTests.Defects.DefectProjectionMemoryTests.Run();
        Negaflow.Shell.UnitTests.Develop.CropAspectExactnessTests.Run();
        GrainMendDetectionSessionTests.Run();
        GrainMendPreviewBuildStateTests.Run();
        GrainMendOverlayMappingTests.Run();
        GrainMendGuidedGestureTests.Run();
        DevelopTargetTests.Run();
        CustomTargetTests.Run();
        LibraryCullingTests.Run();
        PrintCompositionTests.Run();
        PrintPreviewResolutionTests.Run();
        FrameResidencyTests.Run();
        ThumbnailMemoryTests.Run();
        GpuCacheSettingsTests.Run();
        FrameCacheEngineLimitsTests.Run();
        DevelopRequestStaleDefectSourceTests.Run();
        ScannerFlatbedBatchTests.Run();
        ExportUniqueDestinationTests.Run();
        LibrarySortTests.Run();
        PreviewOrderingTests.Run();
        DevelopMetadataTests.Run();
        DevelopMenuStateTests.Run();
        ScannerMenuStateTests.Run();
        LibraryFolderDevelopmentTests.Run();
        ExportPanelProjectionTests.Run();
        FilmLookMenuProjectionTests.Run();
        GrainMendCardProjectionTests.Run();
        DefectLayerSectionTests.Run();
        DefectLayerFrameInteractionTests.Run();
        DefectUndoFrameOwnershipTests.Run();
        InfraredCleanStatusTests.Run();
        VersionListProjectionTests.Run();
        PasteScopeSummaryTests.Run();
        DevelopPresetNamingTests.Run();
        ScanRotationDefaultTests.Run();
        PixelSamplerTests.Run();
        AppLanguageTests.Run();
        WorkflowShortcutTests.Run();
        EditPersistenceTests.Run();
        LibraryHostTests.Run();
        LibraryBackupScheduleTests.Run();
        LibraryRecoveryTests.Run();
        LibraryUnreadableFrameTests.Run();
        LibraryCatalogRepairNeedTests.Run();
        FrameMarkSyncTests.Run();
        ExportConcurrencyTests.Run();
        PrintOutputProfileTests.Run();
        DevelopPresentationTests.Run();
        DevelopInspectorHeaderTests.Run();
        StaleDefectSourceExportTests.Run();
        FilmstripMultiSelectionTests.Run();
        PrintExportOutputCountTests.Run();
        DevelopPanelTests.Run();
        FrameImportTests.Run();
        FolderImportProbeTests.Run();
        SourceDeletionPlanTests.Run();
        GrainMendPaintOverlayTests.Run();
        PreviewAndAutoAdjustmentTests.Run();
        ExportBatchTests.Run();
        ExportRetryTests.Run();
        LibraryOrganizationTests.Run();
        ScannerWorkflowTests.Run();
        AppUpdateCheckTests.Run();
        PrintOutputTests.Run();
        FilmBaseSidecarTests.Run();
        ScanSessionTests.Run();
        ScannerCapabilityMatrixTests.Run();
        FilmFrameFormatTests.Run();
        LocalAdjustmentTests.Run();
        ScannerCustomFrameRatioTests.Run();
        ScannerHardwareAreaTests.Run();
        QuitAfterFailedSaveTests.Run();
        LibraryCatalogAutoRecoveryTests.Run();
        PrintLayoutTemplateTests.Run();
        PrintWatermarkTests.Run();
        Negaflow.Shell.UnitTests.Agent.AgentControlTests.Run();

        return Report("shell_unit_tests");
    }

    private static int Report(string operation)
    {
        var report = new
        {
            status = Failures.Count == 0 ? "ok" : "failed",
            operation,
            assertions = AssertionCount,
            failures = Failures,
        };
        Console.WriteLine(JsonSerializer.Serialize(report));
        return Failures.Count == 0 ? 0 : 1;
    }

}
