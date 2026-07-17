import Foundation

/// Per-provider schedule and display metadata injected into a poll session.
public struct ProviderPollConfig: Sendable, Equatable {
    public let providerID: ProviderID
    public let displayName: String
    public let baseInterval: TimeInterval
    public let backoffCap: TimeInterval

    public init(
        providerID: ProviderID,
        displayName: String,
        baseInterval: TimeInterval,
        backoffCap: TimeInterval
    ) {
        self.providerID = providerID
        self.displayName = displayName
        self.baseInterval = baseInterval
        self.backoffCap = backoffCap
    }
}

/// Domain critical-alert semantic: provider newly entered the danger tier.
public struct CriticalAlert: Sendable, Equatable {
    public let providerID: ProviderID
    public let message: String

    public init(providerID: ProviderID, message: String) {
        self.providerID = providerID
        self.message = message
    }
}

/// Push payload for shell adapters (UI, notifications, VoiceOver).
public struct PollSessionUpdate: Sendable, Equatable {
    public let snapshots: [UsageSnapshot]
    public let criticalAlerts: [CriticalAlert]

    public init(snapshots: [UsageSnapshot], criticalAlerts: [CriticalAlert]) {
        self.snapshots = snapshots
        self.criticalAlerts = criticalAlerts
    }
}

/// Testable sleep seam for the poll loop.
public protocol Sleeper: Sendable {
    func sleep(seconds: TimeInterval) async throws
}

public struct TaskSleeper: Sleeper {
    public init() {}

    public func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }
}

/// Deep application module: schedule, coalesce, gate edges, snapshot continuity, critical-alert detection.
public actor PollSession {
    public nonisolated let updates: AsyncStream<PollSessionUpdate>

    private let configs: [ProviderPollConfig]
    private let configByID: [ProviderID: ProviderPollConfig]
    private let probes: [ProviderID: any UsageProbe]
    private let cache: SnapshotCache
    private let clock: Clock
    private let sleeper: Sleeper
    private let updateContinuation: AsyncStream<PollSessionUpdate>.Continuation

    private var asleep = false
    private var networkUp = true
    private var backoffs: [ProviderID: Backoff] = [:]
    private var nextDue: [ProviderID: Date] = [:]
    private var snapshots: [UsageSnapshot] = []
    private var pendingProviders: Set<ProviderID> = []
    private var refreshTask: Task<Void, Never>?
    private var loopTask: Task<Void, Never>?
    private var started = false

    public init(
        probes: [any UsageProbe],
        configs: [ProviderPollConfig],
        cache: SnapshotCache,
        clock: Clock = SystemClock(),
        sleeper: Sleeper = TaskSleeper()
    ) {
        let (stream, continuation) = AsyncStream.makeStream(
            of: PollSessionUpdate.self,
            bufferingPolicy: .bufferingNewest(8)
        )
        self.updates = stream
        self.updateContinuation = continuation
        self.configs = configs
        self.configByID = Dictionary(uniqueKeysWithValues: configs.map { ($0.providerID, $0) })
        self.probes = Dictionary(uniqueKeysWithValues: probes.map { ($0.providerID, $0) })
        self.cache = cache
        self.clock = clock
        self.sleeper = sleeper

        let start = Date.distantPast
        for config in configs {
            backoffs[config.providerID] = Backoff(base: config.baseInterval, cap: config.backoffCap)
            nextDue[config.providerID] = start
        }
    }

    deinit {
        loopTask?.cancel()
        refreshTask?.cancel()
        updateContinuation.finish()
    }

    /// Production schedule projection from `ProviderRegistry.production`.
    public static var defaultConfigs: [ProviderPollConfig] {
        ProviderRegistry.production.configs
    }

    public static var defaultConfiguredProviders: [ProviderID] {
        ProviderRegistry.production.providerIDs
    }

    public init(
        registry: ProviderRegistry,
        cache: SnapshotCache,
        clock: Clock = SystemClock(),
        sleeper: Sleeper = TaskSleeper()
    ) {
        self.init(
            probes: registry.probes,
            configs: registry.configs,
            cache: cache,
            clock: clock,
            sleeper: sleeper
        )
    }

    /// Loads disk cache, publishes an initial update, and starts the resident poll loop.
    public func start() async {
        guard started == false else { return }
        started = true

        await cache.loadFromDisk()
        await publishFromCache(criticalAlerts: [])

        loopTask = Task { [weak self] in
            await self?.pollLoop()
        }
    }

    public func refreshNow() async {
        await requestRefresh(Set(configs.map(\.providerID)))
    }

    /// Refreshes a subset of configured providers (poll loop, tests). Same coalesce/gate rules as `refreshNow`.
    func refresh(providers: Set<ProviderID>) async {
        await requestRefresh(providers)
    }

    public func setAsleep(_ value: Bool) async {
        let wasAsleep = asleep
        asleep = value
        if wasAsleep && value == false && networkUp {
            await requestRefresh(Set(configs.map(\.providerID)))
        }
    }

    public func setNetworkUp(_ value: Bool) async {
        let wasUp = networkUp
        networkUp = value
        if wasUp == false && value && asleep == false {
            await requestRefresh(Set(configs.map(\.providerID)))
        }
    }

    // MARK: - Pure helpers (test surface)

    public static func dueProviders(now: Date, nextDue: [ProviderID: Date]) -> Set<ProviderID> {
        Set(nextDue.filter { now >= $0.value }.keys)
    }

    public static func sleepDelay(
        now: Date,
        nextDue: [ProviderID: Date],
        minimum: TimeInterval = 30,
        fallback: TimeInterval = 180
    ) -> TimeInterval {
        guard let earliest = nextDue.values.min() else { return fallback }
        return max(minimum, earliest.timeIntervalSince(now))
    }

    public static func shouldRefreshOnReachabilityChange(
        previousNetworkUp: Bool,
        newNetworkUp: Bool,
        asleep: Bool
    ) -> Bool {
        previousNetworkUp == false && newNetworkUp && asleep == false
    }

    public static func newlyCritical(
        previous: [UsageSnapshot],
        current: [UsageSnapshot],
        displayName: (ProviderID) -> String
    ) -> [CriticalAlert] {
        let previousByProvider = Dictionary(previous.map { ($0.providerID, $0) }) { _, newest in newest }

        return current.compactMap { snapshot -> CriticalAlert? in
            guard hasDisplayableUsage(snapshot) else { return nil }

            let severity = Severity.tightest(in: [snapshot])
            guard Severity.tier(for: severity) == .danger else { return nil }

            let wasDanger = previousByProvider[snapshot.providerID].map { previousSnapshot in
                hasDisplayableUsage(previousSnapshot)
                    && Severity.tier(for: Severity.tightest(in: [previousSnapshot])) == .danger
            } ?? false
            guard wasDanger == false else { return nil }

            let percent = Int((severity * 100).rounded())
            return CriticalAlert(
                providerID: snapshot.providerID,
                message: "\(displayName(snapshot.providerID)) 已用 \(percent)%"
            )
        }
    }

    public static func orderedSnapshots(
        _ snapshots: [UsageSnapshot],
        providerOrder: [ProviderID]
    ) -> [UsageSnapshot] {
        let byProvider = Dictionary(snapshots.map { ($0.providerID, $0) }) { _, newest in newest }
        return providerOrder.compactMap { byProvider[$0] }
    }

    // MARK: - Loop & refresh

    private func pollLoop() async {
        while Task.isCancelled == false {
            await refreshDueIfAllowed()
            let delay = Self.sleepDelay(now: clock.now(), nextDue: nextDue)
            do {
                try await sleeper.sleep(seconds: delay)
            } catch {
                return
            }
        }
    }

    private func refreshDueIfAllowed() async {
        let due = Self.dueProviders(now: clock.now(), nextDue: nextDue)
        guard due.isEmpty == false else { return }
        await requestRefresh(due)
    }

    /// Single-flight refresh with pending-set union (later requests merge in).
    private func requestRefresh(_ providers: Set<ProviderID>) async {
        guard PollGate(asleep: asleep, networkUp: networkUp).shouldPoll else {
            pendingProviders = []
            return
        }
        let known = Set(configs.map(\.providerID))
        let filtered = providers.intersection(known)
        guard filtered.isEmpty == false else { return }

        pendingProviders.formUnion(filtered)

        while pendingProviders.isEmpty == false {
            guard PollGate(asleep: asleep, networkUp: networkUp).shouldPoll else {
                pendingProviders = []
                return
            }

            if let refreshTask {
                await refreshTask.value
                continue
            }

            let task = Task<Void, Never> { [weak self] in
                guard let self else { return }
                await self.drainPendingRefreshes()
            }
            refreshTask = task
            await task.value
            refreshTask = nil
        }
    }

    private func drainPendingRefreshes() async {
        while true {
            guard PollGate(asleep: asleep, networkUp: networkUp).shouldPoll else {
                pendingProviders = []
                return
            }

            let batch = pendingProviders
            pendingProviders = []
            guard batch.isEmpty == false else { return }

            await performRefresh(batch)
        }
    }

    private func performRefresh(_ providers: Set<ProviderID>) async {
        let selected = providers.compactMap { probes[$0] }
        guard selected.isEmpty == false else { return }

        await fetchAndCache(selected)

        let previous = snapshots
        let cached = await cache.all()
        let order = configs.map(\.providerID)
        let updated = Self.orderedSnapshots(cached, providerOrder: order)
        let names = displayNameMap()
        let alerts = Self.newlyCritical(
            previous: previous,
            current: updated,
            displayName: { names[$0] ?? $0.rawValue }
        )
        snapshots = updated
        updateContinuation.yield(PollSessionUpdate(snapshots: updated, criticalAlerts: alerts))

        let now = clock.now()
        for id in providers {
            let snapshot = updated.first { $0.providerID == id }
            if let snapshot, Self.isBackoffFailure(snapshot) {
                backoffs[id]?.recordFailure()
            } else {
                backoffs[id]?.recordSuccess()
            }
            let retryAfter = snapshot.flatMap(Self.retryAfter(from:))
            let base = configByID[id]?.baseInterval ?? 180
            nextDue[id] = backoffs[id]?.nextFireDate(now: now, retryAfter: retryAfter)
                ?? now.addingTimeInterval(base)
        }
    }

    /// Concurrent probe fetch; failures isolated as `.unavailable`. Continuity merge lives in `SnapshotCache`.
    private func fetchAndCache(_ selected: [any UsageProbe]) async {
        let cache = self.cache
        let clock = self.clock

        await withTaskGroup(of: UsageSnapshot.self) { group in
            for probe in selected {
                group.addTask {
                    do {
                        return try await probe.fetch()
                    } catch {
                        return UsageSnapshot(
                            providerID: probe.providerID,
                            windows: [],
                            fetchedAt: clock.now(),
                            state: .unavailable(reason: "\(error)")
                        )
                    }
                }
            }

            for await snapshot in group {
                await cache.putAttempt(snapshot)
            }
        }
    }

    private func publishFromCache(criticalAlerts: [CriticalAlert]) async {
        let cached = await cache.all()
        let order = configs.map(\.providerID)
        let ordered = Self.orderedSnapshots(cached, providerOrder: order)
        snapshots = ordered
        updateContinuation.yield(PollSessionUpdate(snapshots: ordered, criticalAlerts: criticalAlerts))
    }

    private func displayNameMap() -> [ProviderID: String] {
        Dictionary(uniqueKeysWithValues: configs.map { ($0.providerID, $0.displayName) })
    }

    private static func hasDisplayableUsage(_ snapshot: UsageSnapshot) -> Bool {
        guard snapshot.windows.isEmpty == false else { return false }

        switch snapshot.state {
        case .ok, .stale, .rateLimited, .unavailable:
            return true
        case .needsAuth:
            return false
        }
    }

    private static func isBackoffFailure(_ snapshot: UsageSnapshot) -> Bool {
        switch snapshot.state {
        case .rateLimited, .unavailable:
            return true
        case .ok, .stale, .needsAuth:
            return false
        }
    }

    private static func retryAfter(from snapshot: UsageSnapshot) -> Date? {
        guard case .rateLimited(let retryAfter) = snapshot.state else { return nil }
        return retryAfter
    }
}
