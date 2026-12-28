import AppKit
import Combine
import Foundation
import GQuotaKit
import Network
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var snapshots: [UsageSnapshot] = []
    @Published private(set) var board: SnapshotPresentation.Board = .empty
    @Published private(set) var lastUpdated: Date?
    @Published var notificationsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: Self.notificationsEnabledKey)
        }
    }
    @Published private(set) var disabledProviderIDs: Set<ProviderID>

    private let session: PollSession
    private let catalog: [ProviderPollConfig]
    private let monitor: NWPathMonitor
    private let monitorQueue = DispatchQueue(label: "gquota.netmonitor")
    private var lastNotified: [ProviderID: Date] = [:]
    private static let notificationCooldown: TimeInterval = 1_800
    static let notificationsEnabledKey = "notificationsEnabled"
    static let disabledProviderIDsKey = "disabledProviderIDs"
    private var updatesTask: Task<Void, Never>?
    private var reachabilityTask: Task<Void, Never>?
    private var reachabilityContinuation: AsyncStream<Bool>.Continuation?
    private var lifecycleObservers: [ObserverToken] = []

    init() {
        UserDefaults.standard.register(defaults: [
            Self.notificationsEnabledKey: true,
            Self.disabledProviderIDsKey: [String](),
        ])
        self.notificationsEnabled = UserDefaults.standard.bool(forKey: Self.notificationsEnabledKey)
        let storedDisabled = UserDefaults.standard.stringArray(forKey: Self.disabledProviderIDsKey) ?? []
        self.disabledProviderIDs = Set(storedDisabled.compactMap(ProviderID.init(rawValue:)))

        let cache = SnapshotCache(directory: Self.defaultCacheDirectory())
        let registry = ProviderRegistry.production
        self.catalog = registry.configs
        self.session = PollSession(registry: registry, cache: cache)
        self.monitor = NWPathMonitor()

        subscribeLifecycle()
        subscribeReachability()
        start()
    }

    deinit {
        updatesTask?.cancel()
        reachabilityTask?.cancel()
        reachabilityContinuation?.finish()
        monitor.cancel()
        for observer in lifecycleObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer.value)
        }
    }

    func start() {
        guard updatesTask == nil else { return }

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        updatesTask = Task { [weak self] in
            guard let self else { return }
            for await update in self.session.updates {
                await self.apply(update)
            }
        }

        Task { [weak self] in
            await self?.session.start()
        }
    }

    func refreshNow() {
        Task { [weak self] in
            await self?.session.refreshNow()
        }
    }

    var providerCatalog: [ProviderPollConfig] {
        catalog
    }

    func isProviderEnabled(_ providerID: ProviderID) -> Bool {
        !disabledProviderIDs.contains(providerID)
    }

    func setProviderEnabled(_ providerID: ProviderID, enabled: Bool) {
        var updated = disabledProviderIDs
        if enabled {
            updated.remove(providerID)
        } else {
            updated.insert(providerID)
        }
        disabledProviderIDs = updated
        UserDefaults.standard.set(
            updated.map(\.rawValue).sorted(),
            forKey: Self.disabledProviderIDsKey
        )
        rebuildBoard()
    }

    var menuBarIconSegments: [MenuBarIconSegment] {
        board.iconSegments
    }

    var menuBarAccessibilityLabel: String {
        board.menuBarAccessibilityLabel
    }

    /// 系统通知冷却（VoiceOver 不受此约束）。
    nonisolated static func shouldNotify(
        providerID: ProviderID,
        now: Date,
        lastNotified: [ProviderID: Date],
        cooldown: TimeInterval
    ) -> Bool {
        guard let last = lastNotified[providerID] else { return true }
        return now.timeIntervalSince(last) >= cooldown
    }

    nonisolated static func shouldPostNotification(
        enabled: Bool,
        providerID: ProviderID,
        now: Date,
        lastNotified: [ProviderID: Date],
        cooldown: TimeInterval
    ) -> Bool {
        enabled && shouldNotify(providerID: providerID, now: now, lastNotified: lastNotified, cooldown: cooldown)
    }

    private static func defaultCacheDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GQuota", isDirectory: true)
    }

    private func apply(_ update: PollSessionUpdate) {
        snapshots = update.snapshots
        lastUpdated = snapshots.map(\.fetchedAt).max()
        rebuildBoard()

        let now = Date()
        for alert in update.criticalAlerts where isProviderEnabled(alert.providerID) {
            announceCritical(alert.message)
            if Self.shouldPostNotification(
                enabled: notificationsEnabled,
                providerID: alert.providerID,
                now: now,
                lastNotified: lastNotified,
                cooldown: Self.notificationCooldown
            ) {
                postNotification(alert)
                lastNotified[alert.providerID] = now
            }
        }
    }

    private func rebuildBoard() {
        let enabledCatalog = catalog.filter { isProviderEnabled($0.providerID) }
        let enabledSnapshots = snapshots.filter { isProviderEnabled($0.providerID) }
        board = SnapshotPresentation.present(
            snapshots: enabledSnapshots,
            catalog: enabledCatalog,
            referenceDate: Date()
        )
    }

    private func postNotification(_ alert: CriticalAlert) {
        let content = UNMutableNotificationContent()
        content.title = "GQuota"
        content.body = "\(alert.message) · 额度即将用尽"
        let request = UNNotificationRequest(
            identifier: "gquota.critical.\(alert.providerID.rawValue)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    private func announceCritical(_ message: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
    }

    private func subscribeLifecycle() {
        let notificationCenter = NSWorkspace.shared.notificationCenter

        lifecycleObservers.append(ObserverToken(
            notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { [weak self] in
                    await self?.session.setAsleep(true)
                }
            }
        ))

        lifecycleObservers.append(ObserverToken(
            notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { [weak self] in
                    await self?.session.setAsleep(false)
                }
            }
        ))
    }

    private func subscribeReachability() {
        let (stream, continuation) = AsyncStream<Bool>.makeStream()
        reachabilityContinuation = continuation

        monitor.pathUpdateHandler = { path in
            continuation.yield(path.status == .satisfied)
        }

        reachabilityTask = Task { [weak self] in
            for await isSatisfied in stream {
                await self?.session.setNetworkUp(isSatisfied)
            }
        }

        monitor.start(queue: monitorQueue)
    }
}

private struct ObserverToken: @unchecked Sendable {
    let value: NSObjectProtocol

    init(_ value: NSObjectProtocol) {
        self.value = value
    }
}
