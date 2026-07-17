import Foundation

/// Snapshot store: memory + disk continuity for display data (never tokens).
///
/// **Continuity policy (single place):**
/// - `putAttempt` merges soft-failure attempts with prior windows (stale / rateLimited / unavailable).
/// - `needsAuth` and successful `.ok` replace prior windows.
/// - Cold start from disk always restores state as `.stale(since: fetchedAt)` — retry-after and live
///   ok/rateLimited are not durable across process restarts (explicit product policy).
public actor SnapshotCache {
    private var memory: [ProviderID: UsageSnapshot] = [:]
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Store a snapshot as-is (no merge). Prefer `putAttempt` for probe results.
    public func put(_ snapshot: UsageSnapshot) {
        memory[snapshot.providerID] = snapshot
        persist(snapshot)
    }

    /// Apply a probe attempt: preserve prior windows when the attempt is a soft failure with empty windows.
    @discardableResult
    public func putAttempt(_ attempt: UsageSnapshot) -> UsageSnapshot {
        let merged = Self.merge(attempt: attempt, preservingFrom: memory[attempt.providerID])
        memory[merged.providerID] = merged
        persist(merged)
        return merged
    }

    public func get(_ id: ProviderID) -> UsageSnapshot? {
        memory[id]
    }

    public func all() -> [UsageSnapshot] {
        ProviderID.allCases.compactMap { memory[$0] }
    }

    public func loadFromDisk() {
        for id in ProviderID.allCases {
            let url = directory.appendingPathComponent("\(id.rawValue).json")
            guard let data = try? Data(contentsOf: url),
                  let dto = try? JSONDecoder().decode(CachedSnapshot.self, from: data),
                  ProviderID(rawValue: dto.provider) == id else {
                continue
            }
            memory[id] = dto.toSnapshot(providerID: id)
        }
    }

    // MARK: - Continuity rules (testable)

    /// Merge rules for a live probe attempt against any prior cached snapshot.
    public static func merge(
        attempt: UsageSnapshot,
        preservingFrom cached: UsageSnapshot?
    ) -> UsageSnapshot {
        guard let cached,
              cached.windows.isEmpty == false,
              attempt.windows.isEmpty,
              shouldPreserveWindows(for: attempt.state)
        else {
            return attempt
        }

        return UsageSnapshot(
            providerID: attempt.providerID,
            windows: cached.windows,
            fetchedAt: cached.fetchedAt,
            state: attempt.state
        )
    }

    public static func shouldPreserveWindows(for state: ProbeState) -> Bool {
        switch state {
        case .stale, .rateLimited, .unavailable:
            return true
        case .ok, .needsAuth:
            return false
        }
    }

    private func persist(_ snapshot: UsageSnapshot) {
        let dto = CachedSnapshot(snapshot)
        guard let data = try? JSONEncoder().encode(dto) else { return }
        try? data.write(to: directory.appendingPathComponent("\(snapshot.providerID.rawValue).json"))
    }
}

struct CachedSnapshot: Codable {
    enum Kind: String, Codable {
        case used
        case remaining
        case credits
        case unknown
    }

    struct Win: Codable {
        let label: String
        let kind: Kind
        let value: Double
        let amount: Decimal?
        let currency: String?
        let resetsAt: Date?
        let estimated: Bool
        let detail: String?
    }

    let provider: String
    let windows: [Win]
    let fetchedAt: Date

    init(_ snapshot: UsageSnapshot) {
        provider = snapshot.providerID.rawValue
        fetchedAt = snapshot.fetchedAt
        windows = snapshot.windows.map { window in
            let kind: Kind
            let value: Double
            let amount: Decimal?
            let currency: String?

            switch window.measure {
            case .usedFraction(let fraction):
                kind = .used
                value = fraction
                amount = nil
                currency = nil
            case .remainingFraction(let fraction):
                kind = .remaining
                value = fraction
                amount = nil
                currency = nil
            case .creditsBalance(let balance, let code):
                kind = .credits
                value = 0
                amount = balance
                currency = code
            case .unknownDenominator(let used):
                kind = .unknown
                value = used
                amount = nil
                currency = nil
            }

            return Win(
                label: window.label,
                kind: kind,
                value: value,
                amount: amount,
                currency: currency,
                resetsAt: window.resetsAt,
                estimated: window.confidence == .estimated,
                detail: window.detail
            )
        }
    }

    /// Disk restore policy: always `.stale(since: fetchedAt)` — see `SnapshotCache` continuity policy.
    func toSnapshot(providerID: ProviderID) -> UsageSnapshot {
        let restoredWindows = windows.map { window in
            let measure: UsageMeasure

            switch window.kind {
            case .used:
                measure = .usedFraction(window.value)
            case .remaining:
                measure = .remainingFraction(window.value)
            case .credits:
                measure = .creditsBalance(
                    amount: window.amount ?? 0,
                    currency: window.currency ?? "USD"
                )
            case .unknown:
                measure = .unknownDenominator(used: window.value)
            }

            return UsageWindow(
                label: window.label,
                measure: measure,
                resetsAt: window.resetsAt,
                confidence: window.estimated ? .estimated : .exact,
                detail: window.detail
            )
        }

        return UsageSnapshot(
            providerID: providerID,
            windows: restoredWindows,
            fetchedAt: fetchedAt,
            state: .stale(since: fetchedAt)
        )
    }
}
