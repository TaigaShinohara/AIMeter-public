import Foundation
import AIMeterCore

extension UsageMonitor {
    func loadOpenAICredentialIfEnabled() {
        guard !requiresCollectionIntroduction, openAIIntegrationEnabled, !openAICredential.isLoaded else { return }
        if openAICredential.load(legacyValue: legacyOpenaiAdminKey) { _ = removeLegacyCredentialPreference() }
    }

    func retryOpenAICredentialLoad() {
        guard !requiresCollectionIntroduction, openAIIntegrationEnabled else { return }
        stopOpenAIRequests()
        if openAICredential.load(legacyValue: legacyOpenaiAdminKey) { _ = removeLegacyCredentialPreference() }
    }

    @discardableResult
    func saveOpenAICredential() -> Bool {
        guard openAIIntegrationEnabled else { return false }
        stopOpenAIRequests()
        discardOpenAIAPIResult()
        guard openAICredential.save() else { return false }
        return removeLegacyCredentialPreference()
    }

    func migrateLegacyOpenAICredential() {
        stopOpenAIRequests()
        let result = openAICredential.migrateLegacy(legacyValue: legacyOpenaiAdminKey)
        finishCredentialMaintenance(result)
    }

    func deleteStoredOpenAICredential() {
        stopOpenAIRequests()
        discardOpenAIAPIResult()
        finishCredentialMaintenance(openAICredential.deleteStored())
    }

    private func finishCredentialMaintenance(_ result: CredentialMaintenance.Result) {
        guard result.canClearLegacy else {
            openaiCredentialMaintenanceStatus = result.status
            return
        }
        openaiCredentialMaintenanceStatus = result.confirmingLegacyRemoval(
            removeLegacyCredentialPreference()).status
    }

    private func removeLegacyCredentialPreference() -> Bool {
        credentialDefaults.removeObject(forKey: "openaiAdminKey")
        let removed = credentialDefaults.object(forKey: "openaiAdminKey") == nil
        openaiCredentialMaintenanceStatus = removed ? .legacyRemovalConfirmed : .legacyRemovalPending
        return removed
    }

    private func stopOpenAIRequests() {
        openAIPermitSlot.revoke()
        openAIPermit?.revoke(); openAITask?.cancel()
        openAIPermit = nil; openAITask = nil
    }

    func stopOpenAIIntegration() {
        stopOpenAIRequests()
        discardOpenAIAPIResult()
        openAICredential.forget()
    }

    func stopGeminiIntegration() {
        geminiPermitSlot.revoke()
        geminiPermit?.revoke(); geminiTask?.cancel()
        geminiPermit = nil; geminiTask = nil
    }

    func integrationSettingChanged(_ key: String, enabled: Bool?) {
        objectWillChange.send()
        if key != "gcpProjectId" { invalidateLocalCollection() }
        if key == "showOpenAISection" {
            stopOpenAIRequests()
            if enabled == false { discardOpenAIAPIResult() }
            // Use the authoritative typed value for the permission transition.
            // A delayed background notification must not erase a newer draft
            // after a subsequent enable transition.
            if enabled == false,
               !IntegrationSettingsObservation.isEnabled(in: credentialDefaults, key: key) { openAICredential.forget() }
        } else {
            stopGeminiIntegration()
            discardGeminiAPIResult()
        }
    }

    private func checkOpenAI(_ permit: IntegrationPermit) throws {
        guard openAIIntegrationEnabled, openAIPermit === permit else { throw CancellationError() }
        try permit.check()
    }

    private func checkGemini(_ permit: IntegrationPermit) throws {
        guard geminiIntegrationEnabled, geminiPermit === permit else { throw CancellationError() }
        try permit.check()
    }

    // Initial, timer, wake and manual refresh all enter this same policy.
    func refreshConfiguredAPIs() async {
        guard !requiresCollectionIntroduction else { return }
        await refreshAntigravityQuota()
        guard !Task.isCancelled else { return }
        let budget = APIReadBudget()
        if openAIIntegrationEnabled {
            loadOpenAICredentialIfEnabled()
            let key = openaiAdminKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                stopOpenAIRequests()
                let permit = IntegrationPermit()
                openAIPermit = permit
                openAIPermitSlot.install(permit)
                let task = Task { await self.fetchOpenAIUsage(apiKey: key, budget: budget, permit: permit) }
                openAITask = task
                await withTaskCancellationHandler { await task.value }
                    onCancel: { permit.revoke(); task.cancel() }
                if openAIPermit === permit { stopOpenAIRequests() }
            } else { discardOpenAIAPIResult() }
        } else { stopOpenAIIntegration() }
        guard !Task.isCancelled else { return }
        #if AIMETER_APP_STORE
        // gcloud execution and its authentication are not verified in Sandbox.
        // Do not attempt them until a Store-specific integration is validated.
        stopGeminiIntegration()
        #else
        if geminiIntegrationEnabled {
            let project = (credentialDefaults.object(forKey: "gcpProjectId") as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if UsageParser.isValidGCPProjectReference(project) {
                stopGeminiIntegration()
                let permit = IntegrationPermit()
                geminiPermit = permit
                geminiPermitSlot.install(permit)
                let task = Task { await self.fetchGeminiUsage(projectId: project, budget: budget, permit: permit) }
                geminiTask = task
                await withTaskCancellationHandler { await task.value }
                    onCancel: { permit.revoke(); task.cancel() }
                if geminiPermit === permit { stopGeminiIntegration() }
            } else { discardGeminiAPIResult() }
        } else {
            stopGeminiIntegration()
            discardGeminiAPIResult()
        }
        #endif
    }

    /// Same rolling windows as the local logs, so the two sources compare.
    private static func windowStart(_ seconds: TimeInterval, now: Date) -> Int {
        Int(now.timeIntervalSince1970 - seconds)
    }

    private func fetchOpenAIUsage(apiKey: String, budget: APIReadBudget, permit: IntegrationPermit) async {
        let now = Date()
        let monthStart = Self.windowStart(30 * 86_400, now: now)
        let weekStart = Self.windowStart(7 * 86_400, now: now)

        do {
            try checkOpenAI(permit)
            let dailyBuckets = try await fetchPaginatedOpenAIBuckets(
                apiKey: apiKey, startTime: monthStart, bucketWidth: "1d", limit: 31,
                budget: budget, permit: permit)
            let hourlyBuckets = try await fetchPaginatedOpenAIBuckets(
                apiKey: apiKey, startTime: weekStart, bucketWidth: "1h", limit: 168,
                budget: budget, permit: permit)
            let cost = try await fetchPaginatedOpenAICosts(
                apiKey: apiKey, startTime: monthStart, budget: budget, permit: permit)
            try checkOpenAI(permit)
            // Count the hourly bucket that overlaps the start of each window.
            func recent(_ seconds: TimeInterval) throws -> Int {
                try UsageParser.totalTokens(in: hourlyBuckets, since: Self.windowStart(seconds + 3_599, now: now))
            }
            let result = APIUsageResult(
                monthly: try UsageParser.totalTokens(in: dailyBuckets),
                weekly: try UsageParser.totalTokens(in: hourlyBuckets),
                daily: try recent(86_400),
                fiveHours: try recent(5 * 3_600),
                twoHours: try recent(2 * 3_600),
                costUSD: cost,
                fetchedAt: Date())
            // Everything arrived: publish it in one step.
            openAIAPIResult = result
            openaiAPIError = nil
            applyAPIResults()
            recordUsageUpdate()
        } catch {
            guard !(error is CancellationError), (try? checkOpenAI(permit)) != nil else { return }
            #if AIMETER_APP_STORE
            let hasLocalValue = storeBoard.hasUsage("openai")
            #else
            let hasLocalValue = true
            #endif
            openaiAPIError = openAIAPIResult != nil ? "OpenAI APIを取得できず、前回の取得値を表示しています"
                : hasLocalValue ? "OpenAI APIを取得できず、このMacのログの値を表示しています"
                : "OpenAI APIを取得できません。キーを確認してください"
        }
    }

    private func fetchPaginatedOpenAIBuckets(
        apiKey: String,
        startTime: Int,
        bucketWidth: String,
        limit: Int,
        budget: APIReadBudget,
        permit: IntegrationPermit
    ) async throws -> [UsageParser.BucketTokenRecord] {
        var allBuckets: [UsageParser.BucketTokenRecord] = []
        var nextPage: String? = nil
        var pageCount = 0
        var seenPages = Set<String>()

        repeat {
            try checkOpenAI(permit)
            pageCount += 1
            var components = URLComponents(string: "https://api.openai.com/v1/organization/usage/completions")
            var queryItems = [
                URLQueryItem(name: "start_time", value: "\(startTime)"),
                URLQueryItem(name: "bucket_width", value: bucketWidth),
                URLQueryItem(name: "limit", value: "\(limit)")
            ]
            if let page = nextPage {
                queryItems.append(URLQueryItem(name: "page", value: page))
            }
            components?.queryItems = queryItems
            guard let url = components?.url else { throw URLError(.badURL) }

            var req = URLRequest(url: url)
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

            let data = try await apiClient.data(for: req, budget: budget, permit: permit)

            try checkOpenAI(permit)
            let parsed = try UsageParser.parseOpenAIUsagePageWithBuckets(data: data)
            allBuckets.append(contentsOf: parsed.buckets)
            nextPage = parsed.nextPage
            if let nextPage, nextPage.utf8.count > 4096 || !seenPages.insert(nextPage).inserted {
                throw BoundedAPIClient.Failure.limit
            }
        } while nextPage != nil && pageCount < 10
        guard nextPage == nil else { throw BoundedAPIClient.Failure.limit }
        return allBuckets
    }

    private func fetchPaginatedOpenAICosts(apiKey: String, startTime: Int, budget: APIReadBudget, permit: IntegrationPermit) async throws -> Double {
        var totalCost = 0.0
        var nextPage: String? = nil
        var pageCount = 0
        var seenPages = Set<String>()

        repeat {
            try checkOpenAI(permit)
            pageCount += 1
            var components = URLComponents(string: "https://api.openai.com/v1/organization/costs")
            var queryItems = [
                URLQueryItem(name: "start_time", value: "\(startTime)"),
                URLQueryItem(name: "bucket_width", value: "1d"),
                URLQueryItem(name: "limit", value: "31")
            ]
            if let page = nextPage {
                queryItems.append(URLQueryItem(name: "page", value: page))
            }
            components?.queryItems = queryItems
            guard let url = components?.url else { throw URLError(.badURL) }

            var req = URLRequest(url: url)
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

            let data = try await apiClient.data(for: req, budget: budget, permit: permit)

            try checkOpenAI(permit)
            let parsed = try UsageParser.parseOpenAICostsPage(data: data)
            totalCost = try UsageNumber.add(totalCost, parsed.costUSD)
            nextPage = parsed.nextPage
            if let nextPage, nextPage.utf8.count > 4096 || !seenPages.insert(nextPage).inserted {
                throw BoundedAPIClient.Failure.limit
            }
        } while nextPage != nil && pageCount < 10
        guard nextPage == nil else { throw BoundedAPIClient.Failure.limit }
        return totalCost
    }

    private func fetchGeminiUsage(projectId: String, budget: APIReadBudget, permit: IntegrationPermit) async {
        guard (try? checkGemini(permit)) != nil else { return }
        guard let token = await configuredGcloudToken(budget: budget, permit: permit) else {
            if (try? checkGemini(permit)) != nil { recordGeminiAPIFailure() }
            return
        }
        guard (try? checkGemini(permit)) != nil else { return }
        let now = Date()
        let isoFormatter = ISO8601DateFormatter()
        let endStr = isoFormatter.string(from: now)
        func start(_ seconds: TimeInterval) -> String {
            isoFormatter.string(from: now.addingTimeInterval(-seconds))
        }

        let tokenFilter = #"metric.type="aiplatform.googleapis.com/publisher/online_serving/token_count""#
        let requestCountFilter = #"metric.type="serviceruntime.googleapis.com/api/request_count" AND (resource.labels.service="generativelanguage.googleapis.com" OR resource.labels.service="aiplatform.googleapis.com")"#

        func tokens(_ seconds: TimeInterval) async throws -> Int {
            try await queryCloudMonitoring(projectId: projectId, token: token, filter: tokenFilter,
                                           startStr: start(seconds), endStr: endStr, budget: budget, permit: permit)
        }
        func requests() async throws -> Int {
            try await queryCloudMonitoring(projectId: projectId, token: token, filter: requestCountFilter,
                                           startStr: start(30 * 86_400), endStr: endStr, budget: budget, permit: permit)
        }

        do {
            let monthly: Int
            do {
                monthly = try await tokens(30 * 86_400)
            } catch {
                _ = try? await requests()
                throw error
            }
            if monthly > 0 {
                let weekly = try await tokens(7 * 86_400)
                let daily = try await tokens(86_400)
                let fiveHours = try await tokens(5 * 3_600)
                let twoHours = try await tokens(2 * 3_600)
                try checkGemini(permit)
                geminiAPIResult = APIUsageResult(monthly: monthly, weekly: weekly, daily: daily,
                                                 fiveHours: fiveHours, twoHours: twoHours,
                                                 costUSD: nil, fetchedAt: Date())
                geminiAPIError = nil
                applyAPIResults()
                recordUsageUpdate()
                return
            }

            let reqCount = try await requests()
            try checkGemini(permit)
            discardGeminiAPIResult()
            if reqCount > 0 {
                // The token values on screen are still the local ones.
                geminiStatus = "実ログ（GCP \(reqCount) reqs）"
            }
        } catch {
            guard !(error is CancellationError), (try? checkGemini(permit)) != nil else { return }
            recordGeminiAPIFailure()
        }
    }

    private func recordGeminiAPIFailure() {
        geminiAPIError = geminiAPIResult == nil
            ? "GCPから取得できず、このMacのログの値を表示しています"
            : "GCPから取得できず、前回の取得値を表示しています"
    }

    private func queryCloudMonitoring(
        projectId: String,
        token: String,
        filter: String,
        startStr: String,
        endStr: String,
        budget: APIReadBudget,
        permit: IntegrationPermit
    ) async throws -> Int {
        guard UsageParser.isValidGCPProjectReference(projectId),
              var components = URLComponents(string: "https://monitoring.googleapis.com") else {
            throw URLError(.badURL)
        }
        components.path = "/v3/projects/\(projectId)/timeSeries"
        let queryItems = [
            URLQueryItem(name: "filter", value: filter),
            URLQueryItem(name: "interval.startTime", value: startStr),
            URLQueryItem(name: "interval.endTime", value: endStr)
        ]
        var total = 0
        var nextPage: String?
        var seenPages = Set<String>()
        for _ in 0..<10 {
            try checkGemini(permit)
            components.queryItems = queryItems + (nextPage.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            guard let url = components.url else { throw URLError(.badURL) }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let data = try await apiClient.data(for: request, budget: budget, permit: permit)
            try checkGemini(permit)
            total = try UsageNumber.add(total, UsageParser.parseGeminiMonitoringSeries(data: data))
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            nextPage = (root?["nextPageToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            guard let nextPage else { return total }
            guard nextPage.utf8.count <= 4096, seenPages.insert(nextPage).inserted else {
                throw BoundedAPIClient.Failure.limit
            }
        }
        throw BoundedAPIClient.Failure.limit
    }

    private func configuredGcloudToken(budget: APIReadBudget, permit: IntegrationPermit) async -> String? {
        guard (try? checkGemini(permit)) != nil else { return nil }
        if let gcloudTokenProvider { return await gcloudTokenProvider(budget, permit) }
        return await fetchGcloudAccessToken(budget: budget, permit: permit)
    }

    private func fetchGcloudAccessToken(budget: APIReadBudget, permit: IntegrationPermit) async -> String? {
        guard (try? checkGemini(permit)) != nil,
              (try? budget.remainingSeconds()) != nil else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = GcloudEnvironment.candidates(home: home)
        let worker = Task.detached(priority: .utility) { () async throws -> String? in
            guard let executable = candidates.compactMap({ ExecutableTrust.executable(at: $0) }).first else { return nil }
            let environment = try GcloudEnvironment.make(home: home, inherited: ProcessInfo.processInfo.environment)
            // Revalidate the exact resolved path immediately before spawning.
            guard ExecutableTrust.executable(at: executable) == executable else { return nil }
            var limits = BoundedProcess.Limits()
            let remaining = try budget.remainingSeconds()
            let cleanupAllowance = limits.terminationGrace + limits.killGrace
            guard remaining > cleanupAllowance else { return nil }
            limits.seconds = min(limits.seconds, remaining - cleanupAllowance)
            let output = try await BoundedProcess.run(executable: executable,
                arguments: ["auth", "print-access-token", "--quiet"], environment: environment, limits: limits, permit: permit)
            guard let token = String(data: output.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  BoundedAPIClient.isSafeBearer(token) else { return nil }
            return token
        }
        return await withTaskCancellationHandler {
            try? await worker.value
        } onCancel: { worker.cancel() }
    }
}
