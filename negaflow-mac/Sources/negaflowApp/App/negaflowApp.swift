import AppKit
import Chromabase
import Combine
import CoreImage
import ScannerKit
import SwiftUI

struct PrintPackageExportProgress: Equatable, Sendable {
    let exportID: UUID
    let completedPages: Int
    let totalPages: Int

    var fraction: Double {
        guard totalPages > 0 else { return 0 }
        return min(max(Double(completedPages) / Double(totalPages), 0), 1)
    }

    var percent: Int {
        Int((fraction * 100).rounded())
    }
}

@MainActor
final class AppModel: ObservableObject {
    // 기존 demo catalog/shortcut 호환을 위해 8200i 계열 내부 ID를 기본값으로 유지한다.
    static let mockDeviceID = MockScannerBackend.filmScannerID
    static let mockFlatbedDeviceID = MockScannerBackend.flatbedScannerID
    static let mockDisplayName = "negaflow Scanner"
    static let mockFlatbedDisplayName = "negaflow Flatbed Scanner"

    let mockBackend: ScannerBackend
    var pluginBackends: [ExternalScannerBackend] = []
    let scannerPluginTrustStore: ScannerPluginTrustStore?

    @Published var demoMode = false
    @Published var devices: [ScannerDescriptor] = []
    @Published var installedScannerPlugins: [InstalledScannerPlugin] = []
    @Published var showScannerControls = false
    @Published var selectedDeviceID: String?
    @Published var isDetecting = false
    var didRunStartupScannerCheck = false

    @Published var scanPhase: ScanPhase = .idle
    @Published var scanFraction: Double = 0
    /// 상태 메시지 전용 발행 경계 — 읽는 뷰(상태바/스캔 오버레이)만 이 객체를 관찰한다.
    let statusCenter = StatusMessageCenter()
    /// 최근 오류 기록 — 상태바 빨간 점(클릭/호버)과 진단 리포트가 읽는다. statusMessage 토스트가
    /// 사라진 뒤에도 "무엇이 실패했는지"를 유지한다.
    let errorLog = AppErrorLog()
    /// 실행할 때 한 번 물어본 업데이트 결과. 더보기 메뉴만 관찰한다.
    let appUpdateStore = AppUpdateStore()
    /// 기존 대입 지점(150여 곳)을 유지하는 facade. @Published 가 아니므로 메시지 갱신이
    /// AppModel 전역 무효화를 일으키지 않는다(ObservationBoundaryTests 가 발화 0회를 고정).
    var statusMessage: String {
        get { statusCenter.message }
        set { statusCenter.message = newValue }
    }
    @Published var isScanning = false
    @Published var isScanFinalizationInProgress = false
    @Published var batchTotal = 0
    @Published var batchIndex = 0
    let exportBatchStore = ExportBatchStore()
    let exportAvailabilityStore = ExportAvailabilityStore()
    @Published var selectedExportRecipeID: UUID?
    @Published var isPrintPackageExporting = false
    @Published var printPackageExportProgress: PrintPackageExportProgress?
    /// 마지막 인화 내보내기가 쓴 파일.
    var lastPrintPackageOutputURLs: [URL] = []
    /// 마지막 인화 내보내기가 실패한 이유.
    var lastPrintPackageFailure: String?
    @Published var activeWorkspaceModule: WorkspaceModule = .develop {
        didSet {
            guard activeWorkspaceModule != oldValue else { return }
            if oldValue == .print && activeWorkspaceModule != .print {
                discardPrintPackagePreviews()
            }
            guard activeWorkspaceModule == .print || oldValue == .print else { return }
            let previousProof = displaySoftProofSettings(
                for: actionableFrame,
                in: oldValue
            )
            let currentProof = displaySoftProofSettings(
                for: actionableFrame,
                in: activeWorkspaceModule
            )
            guard !softProofSettingsAreEquivalent(previousProof, currentProof) else { return }
            softProofConfigurationRevision &+= 1
        }
    }
    @Published var libraryCullingMode = LibraryCullingMode.grid

    let frameStore = FrameStore()
    let rollStore = RollStore()
    let stackStore = StackStore()
    let libraryImportProgressStore = LibraryImportProgressStore()
    @Published var selectedFrameIDs: Set<UUID> = []
    /// 카탈로그에서 되살린 "마지막으로 작업하던 사진". 시작 직후 한 번만 쓰고 비운다 —
    /// 남겨 두면 사용자가 다른 사진을 고른 뒤에도 이 값으로 되돌아간다.
    var restoredLastActiveFrameID: UUID?
    @Published var interactionScopeFrameIDs: [UUID]?
    var frameSelectionAnchorID: UUID?
    var softProofRefreshTask: Task<Void, Never>?
    let frameCacheManager = FrameCacheManager()
    let processMemoryOverhead = ProcessMemoryOverhead()
    /// 결함 기록 항목을 메모리에 올린 사진. `releaseIdleDefectRecipes` 가 비운다.
    var loadedDefectRecipeIDs: Set<UUID> = []
    /// 상주 프레임 한도 설정(자동/수동). 설정 화면이 바인딩하고, 바뀌면 캐시 한도에 즉시 반영된다.
    let frameCacheResidencyStore = FrameCacheResidencyStore()
    private var memoryPressureMonitor: MemoryPressureMonitor?
    let pixelSamplerStore = PixelSamplerStore()
    let developController: DevelopController
    var selectedFrameDevelopTask: Task<Void, Never>?
    /// 선택한 사진의 이웃 결함 기록 파일을 페이지 캐시에 올리는 작업. 선택이 바뀌면 취소한다.
    var defectRecordWarmTask: Task<Void, Never>?
    var neighborCameraRAWPrefetchTask: Task<Void, Never>?
    var neighborCameraRAWPrefetchFrameID: UUID?
    /// 마지막으로 사진을 넘긴 방향(다음 +1, 이전 -1). 미리 준비할 이웃을 고른다.
    var selectionStep = 1
    var selectionDecodeHead: SelectionDecodeHead?
    var selectionRenderHead: SelectionRenderHead?
    var neighborRenderHead: SelectionRenderHead?
    var presentedFirstImage: PresentedFirstImage?
    var sequentialLibraryDevelopmentTask: Task<Void, Never>?
    /// 순서 대기열에서 아직 그리지 않은 사진(묶음별).
    var queuedDevelopmentFrameIDs: [UUID: Set<UUID>] = [:]
    let relativeAdjustmentDevelopQueue = RelativeAdjustmentDevelopQueue()
    var relativeAdjustmentGesture: RelativeAdjustmentGesture?
    var printPackagePreviewTask: Task<Void, Never>?

    @Published var libraryFolders: [LibraryFolder] = [] {
        didSet { updateLibraryFileSystemMonitoring() }
    }
    @Published var isSourceMoveInProgress = false
    @Published var sourceAvailabilityRevision: UInt64 = 0
    /// 조회 캐시의 세대. 값을 끄는 동안에도 올라가므로 화면 알림은 따로 보낸다.
    var libraryQueryGeneration: UInt64 = 0
    var libraryQueryNotificationTask: Task<Void, Never>?
    var libraryQueryContextCache: LibraryQueryContext?
    var libraryBrowserProjectionCache: LibraryBrowserProjectionCache?
    var libraryFrameIDsSnapshot: [UUID] = []
    var libraryFramesByIDCache: [UUID: ScanFrame] = [:]
    var libraryFolderProjectionRevision: UInt64 = 0
    var libraryFolderSectionsCache: [LibraryFolderSection]?
    var libraryFolderTreeProjectionCache: LibraryFolderTreeProjectionCache?
    var librarySourceAvailabilityCache: [UUID: LibrarySourceAvailability]?
    var libraryFolderAvailabilityCache: [UUID: Bool] = [:]
    var frameQueryObservations: [UUID: LibraryFrameQueryObservation] = [:]
    var sourceAvailabilityRefreshTask: Task<Void, Never>?
    var sourceAvailabilityRefreshID = UUID()
    var folderAvailabilityRefreshTask: Task<Void, Never>?
    var folderAvailabilityRefreshID = UUID()
    let libraryFileSystemMonitor = LibraryFileSystemMonitor()
    var pendingLibraryFileSystemRefreshPaths: Set<String> = []
    var libraryFileSystemRefreshTask: Task<Void, Never>?

    let exportSettingsStore: ExportSettingsStore
    let exportRecipeStore: ExportRecipeStore
    let printWorkspaceSettingsStore: PrintWorkspaceSettingsStore
    let printLayoutTemplateStore: PrintLayoutTemplateStore
    let presentationPreferencesStore: PresentationPreferencesStore
    let workflowShortcutStore: WorkflowShortcutStore
    /// 프루프/목적지 색역 표시 설정이 바뀔 때 증가한다. 비동기 렌더가 이전 설정의 결과를
    /// 새 프리뷰에 적용하지 못하게 하고, 비활성 프레임의 stale 프루프를 재선택 시 감지한다.
    var softProofConfigurationRevision: UInt64 = 0
    let diskStorage: DiskStorageStore
    let backupDestinationStore: LibraryBackupDestinationStore
    let backupScheduleStore: LibraryBackupScheduleStore
    private var storeCancellables: Set<AnyCancellable> = []

    let thumbnailDiskCache = ThumbnailDiskCache()
    let libraryCatalogURL: URL
    let libraryDefectDirectoryURL: URL
    let libraryBackupDirectoryURL: URL
    var libraryProcessLock: LibraryProcessLock?
    var libraryPersistenceEnabled = false
    var libraryCatalogBlockReason: LibraryCatalogOpenFailure?
    /// 이번에 열면서 카탈로그를 되돌린 내역. 진단에만 쓰고 저장하지는 않는다.
    var libraryCatalogRepairReport: LibraryCatalogRepairReport?
    @Published var ambiguousExportCommitTransactionIDs: [UUID] = []
    @Published var preservableExportCommitTransactionIDs: [UUID] = []
    @Published var libraryLifecycleState: LibraryLifecycleState = .idle
    // 저장 세대 카운터는 모델 내부 로직 전용(뷰/구독 읽기 없음) — @Published 로 두면
    // 현상 슬라이더 틱마다(frame 변경 → scheduleLibrarySave → markDirty) 앱 전역이
    // 무효화된다. 반응형 소비자가 생기면 그때 전용 store 로 분리한다(ObservationBoundaryTests).
    var libraryCatalogDirtyGeneration: UInt64 = 0
    var libraryCatalogPersistedGeneration: UInt64 = 0
    @Published var libraryCatalogPersistenceError: LibraryCatalogPersistenceError?
    @Published var scanSessions: [ScanSession] = []
    @Published var scanRollAssignments: [LibraryScanRollAssignment] = []
    @Published var manualCollections: [LibraryManualCollection] = []
    @Published var smartCollections: [LibrarySmartCollection] = []
    @Published var savedSearches: [LibrarySavedSearch] = []
    @Published var libraryPendingRestoreMarker: LibraryPendingRestoreMarker?
    @Published var isLibraryMaintenanceInProgress = false
    /// 진단 패널의 카탈로그 복구/재설치가 요청한 재실행. 종료가 취소되면 되돌린다.
    var isRelaunchRequested = false
    /// 재설치가 다음 실행에 적용할 세대를 예약하고 재실행을 요청했다. 종료 커밋을 건너뛴다.
    var isLibraryReinstallPendingRelaunch = false
    /// 재실행을 위한 종료 요청. 테스트는 실제 종료 대신 호출 여부만 본다.
    /// 지금 도는 MainActor 작업 안에서 바로 부르면 AppKit의 종료 대기(terminateLater) 루프가 그
    /// 작업 안에 중첩돼, 종료 커밋 완료를 알리는 다음 MainActor 작업이 돌지 못하고 멈춘다. 메뉴의
    /// 종료처럼 런루프 차례에서 부른다.
    var requestTerminationForRelaunch: @MainActor () -> Void = {
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }
    var didRestoreLibrary = false
    var librarySaveTask: Task<Void, Never>?
    /// 디스크 보정 RAW 정리 예약(`sweepCleanedRawDisk`).
    var cleanedRawDiskSweepTask: Task<Void, Never>?
    /// 실행 중 자동 백업 예약. 종료는 이것을 기다리지 않는다.
    var sessionBackupTask: Task<Void, Never>?
    /// v2 결함 기록의 v3 저장 이전(`startDefectStorageCompaction`).
    var defectStorageCompactionTask: Task<Void, Never>?
    var isAcknowledgedLibraryTransactionActive = false
    var librarySaveRequestedDuringTransaction = false
    var isLibraryTerminationSaveInProgress = false
    var libraryTerminationAttemptGeneration: UInt64?
    var frameObservations: [UUID: AnyCancellable] = [:]
    var libraryFrameRecordCache: [UUID: LibraryFrameRecord] = [:]
    var dirtyLibraryFrameRecordIDs: Set<UUID> = []
    /// 앱이 직접 소유하는 되돌리기 히스토리. 창 환경의 UndoManager(@Environment(\.undoManager))는
    /// 화면·창 구성에 따라 없거나 교체되고, weak 로 물고 있으면 등록만 된 채 조용히 사라진다 —
    /// "되돌릴 수 있습니다"라고 안내하고도 ⌘Z 가 아무 일도 하지 않던 원인이다.
    var catalogUndoManager: UndoManager? = UndoManager()
    /// 사진별 편집 되돌리기 기준점(필름 종류·프리셋·현상 파라미터·기하 변형).
    var frameEditBaselines: [UUID: FrameEditSnapshot] = [:]
    var frameEditCoalesceTasks: [UUID: Task<Void, Never>] = [:]
    var isApplyingFrameEditHistory = false
    var printSettingsHistoryCancellables = Set<AnyCancellable>()
    var printSettingsCoalesceTask: Task<Void, Never>?
    var isApplyingPrintSettingsHistory = false

    @Published var copiedDevelopSettings: DevelopSettingsSnapshot?
    @Published var developSettingsPasteScope = DevelopSettingsPasteScope.all
    @Published var snapshotCompareState: SnapshotCompareState?
    @Published var userDevelopPresets: [DevelopUserPreset] = [] {
        didSet { saveUserDevelopPresets() }
    }

    /// 현상 파이프라인이 현재 사용할 프로세스 계열. 스캐너의 원본 필름 분류와 독립적으로 바꿀 수 있다.
    @Published var filmType: FilmType = .colorNegative
    /// 프로세스 목록에서 디지털 사진을 고른 상태인지. 프레임이 없을 때의 표시 기본값이다.
    @Published var isDigitalSource = false
    /// 스캐너 요청과 스캔 원본 폴더 분류에 사용하는 물리 필름 종류.
    @Published var scanFilmType: FilmType = .colorNegative
    /// 스캔 결과에 처음 적용할 현상 프로세스. 기본값은 `scanFilmType`과 함께 움직인다.
    @Published var scanDevelopFilmType: FilmType = .colorNegative
    /// nil이면 현재 앱 언어의 `untitledFilm`을 표시하고 실제 폴더명에도 사용한다.
    @Published var scanFolderNameDraft: String?
    @Published var developTarget: DevelopTarget = .main
    @Published var scannerProfileID: String?
    @Published var resolutionChoice: Resolution = .r3600
    @Published var bitDepthChoice: BitDepth = .sixteen
    @Published var colorModeChoice: ColorMode = .color
    @Published var multiExposureEnabled = false
    @Published var scannerBrightness: Double = 0
    @Published var scannerContrast: Double = 0
    @Published var scanFrameFormat: FilmFrameFormat = .fullFrame35mm
    /// 규격 목록에 없는 필름용 수동 비율(가로 : 세로, 단위 없음). 켜져 있으면 규격 대신 쓴다.
    @Published var scanUsesCustomFrameSize = false
    /// 처음 켤 때 그때 고른 규격의 비율로 채우고, 이후에는 마지막으로 넣은 값을 기억한다.
    @Published var scanCustomFrameRatio: FilmFrameRatio?
    /// 수동 비율을 실제 크기로 세울 필름 폭(mm). 자동 검출이 맞춘 쪽을 기억해 다음 프레임
    /// 제안에도 쓴다.
    var scanCustomFrameAcrossMM: Double = FilmFrameRatio.candidateAcrossMM[0]
    @Published var scannerSimulatorIncludesPerforation = false
    @Published var scannerSimulatorFrameOrientation: FilmFrameOrientation = .landscape
    @Published var scannerSimulatorFrameCount = 6
    @Published var selectedHardwareScanArea: ScanArea?
    var flatbedScanRegionRevision: UInt64 = 0
    @Published var flatbedScanRegions: [FlatbedScanRegion] = [] {
        didSet { flatbedScanRegionRevision &+= 1 }
    }
    @Published var selectedFlatbedScanRegionID: UUID?
    /// 복사해 둔 프레임의 크기(프리뷰 기준 비율). 붙여넣기는 이 크기를 그대로 쓴다.
    @Published var copiedFlatbedScanRegionSize: CGSize?
    @Published var flatbedFrameDetectionMode: FlatbedFrameDetectionMode = .automatic
    @Published var flatbedPreviewFrameID: UUID?
    @Published var flatbedPreviewScanArea: ScanArea?
    @Published var infraredEnabled = false
    @Published var nextScanOrientation: ImageTransform = .identity
    @Published var beforeAfterCompareActive = false
    @Published var beforeAfterMainCompareActive = false
    @Published var beforeAfterToggleRequest = 0
    var pendingDevelopToolShortcutAction: WorkflowShortcutAction?
    @Published var developToolShortcutRequest = 0
    var canvasDisplayTargetPixels: CGFloat = 0
    @Published var capabilities: ScannerCapabilities?
    /// 진단 리포트 전용 스토어 — 팝오버가 이 객체를 관찰한다(AppModel 전역 무효화 없음).
    let diagnosticsCenter = DiagnosticsCenter()

    @Published var exportWriteSidecar = false
    let presets: [LookPreset] = PresetRegistry.loadAll()
    let scannerProfiles: [ScannerProfile] = ScannerProfileRegistry.loadAll()
    var lastProgressUpdateAt: Date = .distantPast
    var lastProgressFraction: Double = -1
    var lastProgressPhase: ScanPhase = .idle
    var lastProgressMessage = ""
    var capabilityRequestID: UUID?
    var activeScanSessionID: UUID?
    var activeScannerBackend: ScannerBackend?
    var reservedExportArtifactPaths: Set<String> = []
    var activeExportBatchPlans: [ExportBatchPlan] = []

    init(
        exportSettingsStore: ExportSettingsStore? = nil,
        exportRecipeStore: ExportRecipeStore? = nil,
        printWorkspaceSettingsStore: PrintWorkspaceSettingsStore? = nil,
        printLayoutTemplateStore: PrintLayoutTemplateStore? = nil,
        presentationPreferencesStore: PresentationPreferencesStore? = nil,
        workflowShortcutStore: WorkflowShortcutStore? = nil,
        diskStorageStore: DiskStorageStore? = nil,
        backupDestinationStore: LibraryBackupDestinationStore? = nil,
        backupScheduleStore: LibraryBackupScheduleStore? = nil,
        scannerDemoBackend: ScannerBackend? = nil,
        scannerPluginTrustStore: ScannerPluginTrustStore? = ScannerPluginTrustStore.default,
        libraryCatalogURL: URL? = nil,
        libraryDefectDirectoryURL: URL? = nil,
        libraryBackupDirectoryURL: URL? = nil,
        developController: DevelopController? = nil
    ) {
        self.developController = developController ?? DevelopController()
        self.mockBackend = scannerDemoBackend ?? MockScannerBackend()
        self.scannerPluginTrustStore = scannerPluginTrustStore
        self.exportSettingsStore = exportSettingsStore ?? ExportSettingsStore()
        self.exportRecipeStore = exportRecipeStore ?? ExportRecipeStore()
        self.printWorkspaceSettingsStore = printWorkspaceSettingsStore ?? PrintWorkspaceSettingsStore()
        self.printLayoutTemplateStore = printLayoutTemplateStore ?? PrintLayoutTemplateStore()
        self.presentationPreferencesStore = presentationPreferencesStore ?? PresentationPreferencesStore()
        self.workflowShortcutStore = workflowShortcutStore ?? WorkflowShortcutStore()
        self.diskStorage = diskStorageStore ?? DiskStorageStore()
        self.backupDestinationStore = backupDestinationStore ?? LibraryBackupDestinationStore()
        self.backupScheduleStore = backupScheduleStore ?? LibraryBackupScheduleStore()
        self.libraryCatalogURL = libraryCatalogURL ?? LibraryCatalogFile.defaultURL()
        self.libraryDefectDirectoryURL = libraryDefectDirectoryURL
            ?? DefectSidecarFile.defaultDirectoryURL()
        self.libraryBackupDirectoryURL = libraryBackupDirectoryURL
            ?? LibraryBackupStore.defaultDirectoryURL()
        frameStore.objectWillChange.sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)
        rollStore.objectWillChange.sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)
        stackStore.objectWillChange.sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)
        self.diskStorage.objectWillChange.sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)
        self.backupDestinationStore.objectWillChange.sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)
        self.backupScheduleStore.objectWillChange.sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)
        self.exportSettingsStore.objectWillChange.sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)
        self.exportRecipeStore.objectWillChange.sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)
        self.printWorkspaceSettingsStore.objectWillChange.sink { [objectWillChange] _ in
            objectWillChange.send()
        }
        .store(in: &storeCancellables)
        observePrintWorkspaceSettingsHistory()
        observePrintWatermarkLogoProblems()
        self.printLayoutTemplateStore.objectWillChange.sink { [objectWillChange] _ in
            objectWillChange.send()
        }
        .store(in: &storeCancellables)
        // 선택적 브리지(관찰 경계 축소 2단계): 배치 아이템 상태 틱은 프레임당 2회 발행되는
        // 최고 빈도 스트림인데 읽는 뷰(ExportBatchProgressView)가 store 를 직접 관찰하므로
        // 앱 전역으로 중계하지 않는다. AppModel 파생 상태(canExportSelection 의
        // exportBatchStore.isRunning 의존)가 필요로 하는 isRunning 전이만 발행한다(배치당 2회).
        exportBatchStore.$isRunning.removeDuplicates().dropFirst()
            .sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)
        self.presentationPreferencesStore.objectWillChange.sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)
        self.workflowShortcutStore.objectWillChange.sink { [objectWillChange] _ in objectWillChange.send() }
            .store(in: &storeCancellables)

        userDevelopPresets = loadUserDevelopPresets()
        frameStore.$frames.sink { [weak self] frames in
            guard let self else { return }
            MainActor.assumeIsolated { self.frameListDidChange(frames) }
        }
        .store(in: &storeCancellables)
        rollStore.$rolls.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.scheduleLibrarySave()
                self.invalidateLibraryQueryContext()
            }
        }
        .store(in: &storeCancellables)
        rollStore.$activeRollID.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.scheduleLibrarySave()
                self.invalidateLibraryQueryContext()
            }
        }
        .store(in: &storeCancellables)
        stackStore.$stacks.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.scheduleLibrarySave() }
        }
        .store(in: &storeCancellables)
        $scanSessions.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.scheduleLibrarySave()
                self.invalidateLibraryQueryContext()
            }
        }
        .store(in: &storeCancellables)
        $libraryFolders.dropFirst().sink { [weak self] folders in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.scheduleLibraryFolderAvailabilitySnapshot(folders)
                self.invalidateLibraryFolderProjection()
                self.invalidateLibraryQueryContext()
            }
        }
        .store(in: &storeCancellables)
        $scanRollAssignments.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.scheduleLibrarySave() }
        }
        .store(in: &storeCancellables)
        $manualCollections.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.scheduleLibrarySave()
                self.invalidateLibraryQueryContext()
            }
        }
        .store(in: &storeCancellables)
        $smartCollections.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.scheduleLibrarySave() }
        }
        .store(in: &storeCancellables)
        $savedSearches.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.scheduleLibrarySave() }
        }
        .store(in: &storeCancellables)

        let defectTempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("negaflow-defects", isDirectory: true)
        try? FileManager.default.removeItem(at: defectTempDirectory)

        memoryPressureMonitor = MemoryPressureMonitor { [weak self] pressure in
            Task { @MainActor [weak self] in
                self?.applyFrameCachePressure(pressure)
            }
        }
    }
}
