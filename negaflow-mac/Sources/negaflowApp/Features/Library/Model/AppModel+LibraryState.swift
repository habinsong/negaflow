extension AppModel {
    var frames: [ScanFrame] {
        get { frameStore.frames }
        set { frameStore.frames = newValue }
    }

    var allowsLibraryMutation: Bool {
        (libraryLifecycleState == .idle || libraryLifecycleState == .ready)
            && !isScanFinalizationInProgress
            && !isSourceMoveInProgress
    }

    var hasUnsavedLibraryChanges: Bool {
        libraryCatalogPersistedGeneration < libraryCatalogDirtyGeneration
    }

    @discardableResult
    func markLibraryCatalogDirty() -> UInt64 {
        libraryCatalogDirtyGeneration &+= 1
        return libraryCatalogDirtyGeneration
    }

    func recordLibraryCatalogWriteResult(generation: UInt64, succeeded: Bool) {
        guard generation > 0, generation <= libraryCatalogDirtyGeneration else { return }
        if succeeded {
            guard generation > libraryCatalogPersistedGeneration else { return }
            libraryCatalogPersistedGeneration = generation
            if let error = libraryCatalogPersistenceError,
               error.generation <= generation {
                libraryCatalogPersistenceError = nil
            }
            scheduleSessionBackupAfterSave()
            return
        }

        guard generation > libraryCatalogPersistedGeneration else { return }
        if let error = libraryCatalogPersistenceError,
           error.generation > generation {
            return
        }
        libraryCatalogPersistenceError = LibraryCatalogPersistenceError(generation: generation)
    }

    func transitionLibraryLifecycle(to state: LibraryLifecycleState) {
        libraryLifecycleState = state
    }

    func advanceLibraryQueryGeneration() {
        libraryQueryNotificationTask?.cancel()
        libraryQueryNotificationTask = nil
        objectWillChange.send()
        libraryQueryGeneration &+= 1
    }

    /// 슬라이더를 끄는 동안 쓴다. 캐시 세대는 바로 올리고, 모델을 보는 화면 전체를 다시 그리게 하는
    /// 알림은 손을 멈춘 뒤 한 번만 보낸다. 끄는 화면은 프레임을 직접 관찰하므로 영향을 받지 않는다.
    func advanceLibraryQueryGenerationWhileAdjusting() {
        libraryQueryGeneration &+= 1
        libraryQueryNotificationTask?.cancel()
        libraryQueryNotificationTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.libraryQueryNotificationTask = nil
            self.objectWillChange.send()
        }
    }

    func replaceLibraryOrganizerState(
        manualCollections: [LibraryManualCollection],
        smartCollections: [LibrarySmartCollection],
        savedSearches: [LibrarySavedSearch]
    ) {
        self.manualCollections = manualCollections
        self.smartCollections = smartCollections
        self.savedSearches = savedSearches
    }

    func replaceManualCollections(with collections: [LibraryManualCollection]) {
        manualCollections = collections
    }

    func replaceSmartCollections(with collections: [LibrarySmartCollection]) {
        smartCollections = collections
    }

    func replaceSavedSearches(with searches: [LibrarySavedSearch]) {
        savedSearches = searches
    }

    func advanceSourceAvailabilityRevision() {
        sourceAvailabilityRevision &+= 1
    }
}
