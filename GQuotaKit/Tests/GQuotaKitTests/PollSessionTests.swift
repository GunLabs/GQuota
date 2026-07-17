import Foundation
import Testing
@testable import GQuotaKit

private struct Boom: Error, Sendable {}

private struct StubProbe: UsageProbe, Sendable {
    let providerID: ProviderID
    let displayName: String
    let result: @Sendable () async throws -> UsageSnapshot

    init(
        providerID: ProviderID,
        displayName: String,
        result: @escaping @Sendable () async throws -> UsageSnapshot
    ) {
        self.providerID = providerID
        self.displayName = displayName
        self.result = result
    }

    func fetch() async throws -> UsageSnapshot {
        try await result()
    }
}

private struct ImmediateSleeper: Sleeper {
    func sleep(seconds: TimeInterval) async throws {
        // Poll loop cooperation point without wall-clock delay.
        try await Task.sleep(for: .milliseconds(1))
    }
}

private func config(
    _ id: ProviderID,
    name: String,
    base: TimeInterval = 180,
    cap: TimeInterval = 600
) -> ProviderPollConfig {
    ProviderPollConfig(providerID: id, displayName: name, baseInterval: base, backoffCap: cap)
}

private func snapshot(
    _ id: ProviderID,
    measures: [UsageMeasure] = [],
    state: ProbeState = .ok,
    at: Date = Date(timeIntervalSince1970: 1)
) -> UsageSnapshot {
    UsageSnapshot(
        providerID: id,
        windows: measures.enumerated().map { index, measure in
            UsageWindow(
                label: "W\(index)",
                measure: measure,
                resetsAt: nil,
                confidence: .exact,
                detail: nil
            )
        },
        fetchedAt: at,
        state: state
    )
}

private func tempCache() -> SnapshotCache {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    return SnapshotCache(directory: dir)
}

@Test func newlyCriticalFiresWhenProviderCrossesIntoDanger() {
    let previous = [snapshot(.openai, measures: [.usedFraction(0.50)])]
    let current = [snapshot(.openai, measures: [.usedFraction(0.95)])]

    let alerts = PollSession.newlyCritical(previous: previous, current: current) { id in
        id == .openai ? "OpenAI" : id.rawValue
    }

    #expect(alerts == [CriticalAlert(providerID: .openai, message: "OpenAI 已用 95%")])
}

@Test func newlyCriticalDoesNotRepeatWhenAlreadyDanger() {
    let previous = [snapshot(.openai, measures: [.usedFraction(0.92)])]
    let current = [snapshot(.openai, measures: [.usedFraction(0.96)])]

    #expect(PollSession.newlyCritical(previous: previous, current: current) { _ in "OpenAI" }.isEmpty)
}

@Test func newlyCriticalUsesDisplayNameFromClosure() {
    let alerts = PollSession.newlyCritical(
        previous: [snapshot(.copilot, measures: [.usedFraction(0.50)])],
        current: [snapshot(.copilot, measures: [.usedFraction(0.95)])],
        displayName: { _ in "Copilot" }
    )
    #expect(alerts == [CriticalAlert(providerID: .copilot, message: "Copilot 已用 95%")])
}

@Test func dueProvidersReturnsOnlyElapsed() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let due = PollSession.dueProviders(now: now, nextDue: [
        .openai: now.addingTimeInterval(-1),
        .gemini: now.addingTimeInterval(60),
        .claude: .distantPast,
    ])
    #expect(due == [.openai, .claude])
}

@Test func sleepDelaySleepsUntilEarliestDueWithMinimumFloor() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(
        PollSession.sleepDelay(now: now, nextDue: [
            .openai: now.addingTimeInterval(120),
            .claude: now.addingTimeInterval(300),
        ], minimum: 30, fallback: 180) == 120
    )
    #expect(
        PollSession.sleepDelay(now: now, nextDue: [
            .openai: now.addingTimeInterval(-50),
        ], minimum: 30, fallback: 180) == 30
    )
}

@Test func reachabilityEdgeOnlyWhenNetworkBecomesReadyWhileAwake() {
    #expect(
        PollSession.shouldRefreshOnReachabilityChange(
            previousNetworkUp: false,
            newNetworkUp: true,
            asleep: false
        )
    )
    #expect(
        PollSession.shouldRefreshOnReachabilityChange(
            previousNetworkUp: true,
            newNetworkUp: true,
            asleep: false
        ) == false
    )
    #expect(
        PollSession.shouldRefreshOnReachabilityChange(
            previousNetworkUp: false,
            newNetworkUp: true,
            asleep: true
        ) == false
    )
}

@Test func refreshNowPublishesSnapshotsFromProbes() async {
    let cache = tempCache()
    let ok = snapshot(.openai, measures: [.usedFraction(0.4)], at: Date(timeIntervalSince1970: 10))
    let session = PollSession(
        probes: [
            StubProbe(providerID: .openai, displayName: "OpenAI") { ok },
        ],
        configs: [config(.openai, name: "OpenAI")],
        cache: cache,
        clock: FakeClock(Date(timeIntervalSince1970: 10)),
        sleeper: ImmediateSleeper()
    )

    let collector = Task {
        for await update in session.updates {
            if update.snapshots.contains(where: { $0.providerID == .openai && $0.state == .ok }) {
                return update
            }
        }
        Issue.record("expected update")
        return PollSessionUpdate(snapshots: [], criticalAlerts: [])
    }

    await session.refreshNow()
    let update = await collector.value
    #expect(update.snapshots.count == 1)
    #expect(update.snapshots[0].providerID == .openai)
    #expect(update.criticalAlerts.isEmpty)
}

@Test func coalesceMergesPendingProvidersIntoSingleFlight() async {
    let cache = tempCache()
    let gate = AsyncStream.makeStream(of: Void.self)
    // Hold the first probe until both refresh requests are in-flight.
    let release = gate.continuation

    actor FetchLog {
        private(set) var ids: [ProviderID] = []
        func add(_ id: ProviderID) { ids.append(id) }
        func all() -> [ProviderID] { ids }
    }
    let log = FetchLog()

    let openAI = StubProbe(providerID: .openai, displayName: "OpenAI") {
        await log.add(.openai)
        for await _ in gate.stream { break }
        return snapshot(.openai, measures: [.usedFraction(0.1)])
    }
    let gemini = StubProbe(providerID: .gemini, displayName: "Gemini") {
        await log.add(.gemini)
        return snapshot(.gemini, measures: [.usedFraction(0.2)])
    }

    let session = PollSession(
        probes: [openAI, gemini],
        configs: [config(.openai, name: "OpenAI"), config(.gemini, name: "Gemini")],
        cache: cache,
        sleeper: ImmediateSleeper()
    )

    async let first: Void = session.refreshNow()
    // Allow first refresh to enter openAI fetch.
    try? await Task.sleep(for: .milliseconds(20))
    async let second: Void = session.refreshNow()
    try? await Task.sleep(for: .milliseconds(20))
    release.yield(())
    release.finish()
    _ = await (first, second)

    let fetched = await log.all()
    #expect(fetched.contains(.openai))
    #expect(fetched.contains(.gemini))
}

@Test func wakeFromSleepTriggersFullRefresh() async {
    let cache = tempCache()
    actor Counter {
        private(set) var count = 0
        func inc() { count += 1 }
        func value() -> Int { count }
    }
    let counter = Counter()

    let probe = StubProbe(providerID: .openai, displayName: "OpenAI") {
        await counter.inc()
        return snapshot(.openai, measures: [.usedFraction(0.3)])
    }

    let session = PollSession(
        probes: [probe],
        configs: [config(.openai, name: "OpenAI")],
        cache: cache,
        sleeper: ImmediateSleeper()
    )

    await session.setAsleep(true)
    #expect(await counter.value() == 0)

    await session.setAsleep(false)
    #expect(await counter.value() == 1)
}

@Test func networkRecoveryTriggersFullRefreshWhenAwake() async {
    let cache = tempCache()
    actor Counter {
        private(set) var count = 0
        func inc() { count += 1 }
        func value() -> Int { count }
    }
    let counter = Counter()

    let probe = StubProbe(providerID: .openai, displayName: "OpenAI") {
        await counter.inc()
        return snapshot(.openai, measures: [.usedFraction(0.3)])
    }

    let session = PollSession(
        probes: [probe],
        configs: [config(.openai, name: "OpenAI")],
        cache: cache,
        sleeper: ImmediateSleeper()
    )

    await session.setNetworkUp(false)
    #expect(await counter.value() == 0)

    await session.setNetworkUp(true)
    #expect(await counter.value() == 1)
}

@Test func refreshPublishesCriticalAlertOnDangerCrossing() async {
    let cache = tempCache()

    actor State {
        var phase = 0
        func next() -> UsageSnapshot {
            defer { phase += 1 }
            if phase == 0 {
                return snapshot(.openai, measures: [.usedFraction(0.5)], at: Date(timeIntervalSince1970: 1))
            }
            return snapshot(.openai, measures: [.usedFraction(0.95)], at: Date(timeIntervalSince1970: 2))
        }
    }
    let state = State()

    let probe = StubProbe(providerID: .openai, displayName: "OpenAI") {
        await state.next()
    }

    let session = PollSession(
        probes: [probe],
        configs: [config(.openai, name: "OpenAI")],
        cache: cache,
        sleeper: ImmediateSleeper()
    )

    let collector = Task {
        var seen: [CriticalAlert] = []
        for await update in session.updates {
            seen.append(contentsOf: update.criticalAlerts)
            if seen.isEmpty == false { return seen }
        }
        return seen
    }

    await session.refreshNow() // low
    await session.refreshNow() // high → critical
    let alerts = await collector.value
    #expect(alerts == [CriticalAlert(providerID: .openai, message: "OpenAI 已用 95%")])
}
