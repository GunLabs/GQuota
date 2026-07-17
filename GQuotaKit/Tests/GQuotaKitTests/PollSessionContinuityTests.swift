import Foundation
import Testing
@testable import GQuotaKit

private struct Boom: Error, Sendable {}

private struct ResultProbe: UsageProbe, Sendable {
    let providerID: ProviderID
    let displayName: String
    let result: Result<UsageSnapshot, Boom>

    func fetch() async throws -> UsageSnapshot { try result.get() }
}

private func window(_ value: Double = 0.72) -> UsageWindow {
    UsageWindow(
        label: "cached",
        measure: .usedFraction(value),
        resetsAt: Date(timeIntervalSince1970: 1_700_003_600),
        confidence: .exact,
        detail: "cached detail"
    )
}

private func tempCache() -> SnapshotCache {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    return SnapshotCache(directory: dir)
}

private func session(
    probes: [any UsageProbe],
    cache: SnapshotCache
) -> PollSession {
    let configs = probes.map {
        ProviderPollConfig(
            providerID: $0.providerID,
            displayName: $0.displayName,
            baseInterval: 180,
            backoffCap: 600
        )
    }
    return PollSession(
        probes: probes,
        configs: configs,
        cache: cache,
        clock: FakeClock(),
        sleeper: TaskSleeper()
    )
}

@Test func oneProbeFailureDoesNotBlockOthers() async {
    let cache = tempCache()
    let ok = UsageSnapshot(providerID: .gemini, windows: [], fetchedAt: Date(timeIntervalSince1970: 1), state: .ok)
    let s = session(
        probes: [
            ResultProbe(providerID: .openai, displayName: "OpenAI", result: .failure(Boom())),
            ResultProbe(providerID: .gemini, displayName: "Gemini", result: .success(ok)),
        ],
        cache: cache
    )

    await s.refreshNow()

    #expect(await cache.get(.gemini)?.state == .ok)
    let openai = await cache.get(.openai)
    if case .unavailable = openai?.state {} else {
        Issue.record("failed probe should be .unavailable")
    }
}

@Test func refreshOnlyTouchesGivenProviders() async {
    let cache = tempCache()
    let openaiOk = UsageSnapshot(providerID: .openai, windows: [], fetchedAt: Date(timeIntervalSince1970: 1), state: .ok)
    let geminiOk = UsageSnapshot(providerID: .gemini, windows: [], fetchedAt: Date(timeIntervalSince1970: 1), state: .ok)
    let s = session(
        probes: [
            ResultProbe(providerID: .openai, displayName: "OpenAI", result: .success(openaiOk)),
            ResultProbe(providerID: .gemini, displayName: "Gemini", result: .success(geminiOk)),
        ],
        cache: cache
    )

    await s.refresh(providers: [.gemini])

    #expect(await cache.get(.gemini)?.state == .ok)
    #expect(await cache.get(.openai) == nil)
}

@Test func staleRefreshPreservesCachedWindowsAndFetchedAt() async {
    let cache = tempCache()
    let cachedAt = Date(timeIntervalSince1970: 1_700_000_000)
    let refreshAt = Date(timeIntervalSince1970: 1_700_000_300)
    let cached = UsageSnapshot(
        providerID: .openai,
        windows: [window()],
        fetchedAt: cachedAt,
        state: .ok
    )
    await cache.put(cached)

    let s = session(
        probes: [
            ResultProbe(
                providerID: .openai,
                displayName: "OpenAI",
                result: .success(UsageSnapshot(
                    providerID: .openai,
                    windows: [],
                    fetchedAt: refreshAt,
                    state: .stale(since: refreshAt)
                ))
            )
        ],
        cache: cache
    )

    await s.refreshNow()

    let refreshed = await cache.get(.openai)
    #expect(refreshed?.windows == cached.windows)
    #expect(refreshed?.fetchedAt == cachedAt)
    #expect(refreshed?.state == .stale(since: refreshAt))
}

@Test func rateLimitedRefreshPreservesCachedWindowsAndFetchedAt() async {
    let cache = tempCache()
    let cachedAt = Date(timeIntervalSince1970: 1_700_000_000)
    let refreshAt = Date(timeIntervalSince1970: 1_700_000_300)
    let retryAfter = Date(timeIntervalSince1970: 1_700_000_900)
    let cached = UsageSnapshot(
        providerID: .openai,
        windows: [window(0.91)],
        fetchedAt: cachedAt,
        state: .ok
    )
    await cache.put(cached)

    let s = session(
        probes: [
            ResultProbe(
                providerID: .openai,
                displayName: "OpenAI",
                result: .success(UsageSnapshot(
                    providerID: .openai,
                    windows: [],
                    fetchedAt: refreshAt,
                    state: .rateLimited(retryAfter: retryAfter)
                ))
            )
        ],
        cache: cache
    )

    await s.refreshNow()

    let refreshed = await cache.get(.openai)
    #expect(refreshed?.windows == cached.windows)
    #expect(refreshed?.fetchedAt == cachedAt)
    #expect(refreshed?.state == .rateLimited(retryAfter: retryAfter))
}

@Test func unavailableRefreshPreservesCachedWindowsAndFetchedAt() async {
    let cache = tempCache()
    let cachedAt = Date(timeIntervalSince1970: 1_700_000_000)
    let refreshAt = Date(timeIntervalSince1970: 1_700_000_300)
    let cached = UsageSnapshot(
        providerID: .gemini,
        windows: [window(0.66)],
        fetchedAt: cachedAt,
        state: .ok
    )
    await cache.put(cached)

    let s = session(
        probes: [
            ResultProbe(
                providerID: .gemini,
                displayName: "Gemini",
                result: .success(UsageSnapshot(
                    providerID: .gemini,
                    windows: [],
                    fetchedAt: refreshAt,
                    state: .unavailable(reason: "temporary")
                ))
            )
        ],
        cache: cache
    )

    await s.refreshNow()

    let refreshed = await cache.get(.gemini)
    #expect(refreshed?.windows == cached.windows)
    #expect(refreshed?.fetchedAt == cachedAt)
    #expect(refreshed?.state == .unavailable(reason: "temporary"))
}

@Test func needsAuthRefreshDoesNotPreserveCachedWindows() async {
    let cache = tempCache()
    let cached = UsageSnapshot(
        providerID: .openai,
        windows: [window()],
        fetchedAt: Date(timeIntervalSince1970: 1_700_000_000),
        state: .ok
    )
    let authSnapshot = UsageSnapshot(
        providerID: .openai,
        windows: [],
        fetchedAt: Date(timeIntervalSince1970: 1_700_000_300),
        state: .needsAuth
    )
    await cache.put(cached)

    let s = session(
        probes: [ResultProbe(providerID: .openai, displayName: "OpenAI", result: .success(authSnapshot))],
        cache: cache
    )

    await s.refreshNow()

    let refreshed = await cache.get(.openai)
    #expect(refreshed == authSnapshot)
}
