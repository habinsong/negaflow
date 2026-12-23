import Foundation
import ScannerKit

extension AppModel {
    func startApplication(configuration: AppLaunchConfiguration? = .current) async {
        bindFrameCacheResidencySettings()
        prepareDestinationGamutWarning()
        await restoreLibraryOnLaunch()
        LaunchTrace.mark("library restore returned")
        if configuration?.enablesDemoScanner == true {
            await refreshDevices()
        } else {
            await refreshDevicesOnStartup()
        }
        LaunchTrace.mark("devices refreshed")
        prepareUITestFixture(configuration)
        if configuration?.selectsAllFrames == true {
            let frameIDs = frames.map(\.id)
            updateInteractionScope(frameIDs)
            selectedFrameIDs = Set(frameIDs)
        }
        if configuration == nil {
            checkForAppUpdateOnLaunch()
            await runScheduledBackupIfDue()
            LaunchTrace.mark("scheduled backup checked")
        }
        switch configuration?.libraryMaintenance {
        case .repair: await repairLibraryCatalogAndRelaunch()
        case .reinstall: await reinstallLibraryCatalogAndRelaunch()
        case nil: startDefectStorageCompaction()
        }
    }

    private func prepareUITestFixture(_ configuration: AppLaunchConfiguration?) {
        guard let configuration, configuration.importsSyntheticNegative else { return }
        let fixtureURL = configuration.uiTestRoot
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("synthetic-negative.tiff")
        do {
            try FileManager.default.createDirectory(
                at: fixtureURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try MockScannerBackend.writeSyntheticNegative(width: 640, height: 480, to: fixtureURL)
            // 픽스처는 네거티브다. 가져오기 기본(Digital Color)이 아니라 C-41 로 넣는다.
            importImages(urls: [fixtureURL], process: .c41)
            if configuration.createsDropTargetFolder {
                _ = createLibraryFolder(
                    named: "DropTarget",
                    in: configuration.uiTestRoot
                )
            }
        } catch {
            statusMessage = text(.importLibraryRegistrationFailedStatus)
        }
    }
}
