import Foundation
import AIMeterCore

extension UsageMonitor {
    static func localIDs(in subscriptions: [CustomSubscriptionConfig]) -> Set<String> {
        Set(subscriptions.filter(\.isEnabled).map { LocalUsageCollector.baseProviderID($0.id) })
    }

    var enabledLocalProviderIDs: Set<String> {
        var ids = Self.localIDs(in: customSubscriptions)
        if showOpenAISection { ids.insert("openai") }
        if showGeminiSection { ids.insert("gemini") }
        return ids
    }

    func invalidateLocalCollection() {
        localCollectionPermitSlot.revoke()
        localCollectionPermit?.revoke()
        localCollectionTask?.cancel()
        #if AIMETER_APP_STORE
        storeCollectionTask?.cancel()
        #endif
        localCollectionGeneration = UUID()
        if isRefreshing { refreshAfterPolicyChange = true }
    }

    #if AIMETER_APP_STORE
    /// The synchronization boundary the Store selection UI requires. Both this
    /// and the publication of a run happen on the main actor, so a run started
    /// under the previous selection cannot publish after this returns. Panel
    /// cancellation never reaches this method.
    func performStoreSelectionChange(sourceID: String, operation: @escaping () throws -> Void) async throws {
        invalidateLocalCollection()
        // The old selection's value must not outlive it.
        storeBoard.forget(String(sourceID.prefix { $0 != "." }))
        applyStoreBoard()
        defer {
            if !isRefreshing, automaticallyPublishSnapshots { Task { await self.refresh() } }
        }
        try operation()
    }

    private func applyStoreBoard() {
        if let data = storeBoard.usageData {
            applyLocalSnapshot(data)
        } else {
            applyLocalSnapshot(nil)
            applyAPIResults()
            if let date = [openAIAPIResult?.fetchedAt].compactMap({ $0 }).max() { recordUsageUpdate(at: date) }
        }
    }

    func collectStoreLogs() async throws {
        let generation = UUID()
        localCollectionGeneration = generation
        let ids = enabledLocalProviderIDs
        let runner = storeRunner
        let task = Task { try await runner.collect(ids) }
        storeCollectionTask = task
        let reports = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        guard generation == localCollectionGeneration, ids == enabledLocalProviderIDs else {
            throw CancellationError()
        }
        storeBoard.apply(reports)
        applyStoreBoard()
        collectionError = storeBoard.errorMessage
    }
    #endif

    #if !AIMETER_APP_STORE
    func runLocalCollectorScript() async throws -> LocalUsageData {
        let generation = UUID()
        localCollectionGeneration = generation
        let ids = enabledLocalProviderIDs
        let permit = IntegrationPermit()
        localCollectionPermit = permit
        localCollectionPermitSlot.install(permit)
        let paths = customProviderPaths
        let injected = localCollector
        let task = Task {
            if let injected { return try await injected(ids, permit) }
            return try await LocalUsageCollector.collectAndSave(customPaths: paths,
                enabledProviderIDs: ids, commitPermit: permit)
        }
        localCollectionTask = task
        defer {
            if localCollectionGeneration == generation {
                localCollectionTask = nil
                localCollectionPermit = nil
            }
        }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { permit.revoke(); task.cancel() }
        guard generation == localCollectionGeneration, ids == enabledLocalProviderIDs else {
            throw CancellationError()
        }
        try permit.check()
        return result
    }
    #endif
}
