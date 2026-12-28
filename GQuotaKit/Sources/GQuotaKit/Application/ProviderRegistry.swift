import Foundation

/// Catalog of configured providers: display metadata, poll schedule, and probe factories.
public struct ProviderRegistry: Sendable {
    public struct Entry: Sendable {
        public let providerID: ProviderID
        public let displayName: String
        public let baseInterval: TimeInterval
        public let backoffCap: TimeInterval
        /// Reserved for future toggles; production entries are always `true`.
        public let enabled: Bool
        private let makeProbe: @Sendable () -> any UsageProbe

        public init(
            providerID: ProviderID,
            displayName: String,
            baseInterval: TimeInterval,
            backoffCap: TimeInterval,
            enabled: Bool = true,
            makeProbe: @escaping @Sendable () -> any UsageProbe
        ) {
            self.providerID = providerID
            self.displayName = displayName
            self.baseInterval = baseInterval
            self.backoffCap = backoffCap
            self.enabled = enabled
            self.makeProbe = makeProbe
        }

        public var config: ProviderPollConfig {
            ProviderPollConfig(
                providerID: providerID,
                displayName: displayName,
                baseInterval: baseInterval,
                backoffCap: backoffCap
            )
        }

        public func probe() -> any UsageProbe {
            makeProbe()
        }
    }

    /// Enabled entries in catalog order.
    public let entries: [Entry]

    public init(entries: [Entry]) {
        self.entries = entries.filter(\.enabled)
    }

    public var configs: [ProviderPollConfig] {
        entries.map(\.config)
    }

    public var probes: [any UsageProbe] {
        entries.map { $0.probe() }
    }

    public var providerIDs: [ProviderID] {
        entries.map(\.providerID)
    }

    public func displayName(for providerID: ProviderID) -> String? {
        entries.first { $0.providerID == providerID }?.displayName
    }

    /// Built-in providers used by the menu bar app (Claude polls slower due to rate limits).
    public static let production = ProviderRegistry(entries: [
        Entry(
            providerID: .openai,
            displayName: "OpenAI",
            baseInterval: 180,
            backoffCap: 600,
            makeProbe: { OpenAIProbe() }
        ),
        Entry(
            providerID: .gemini,
            displayName: "Gemini",
            baseInterval: 180,
            backoffCap: 600,
            makeProbe: { GeminiProbe() }
        ),
        Entry(
            providerID: .claude,
            displayName: "Claude",
            baseInterval: 300,
            backoffCap: 1_800,
            makeProbe: { ClaudeProbe() }
        ),
        Entry(
            providerID: .copilot,
            displayName: "Copilot",
            baseInterval: 180,
            backoffCap: 600,
            makeProbe: { CopilotProbe() }
        ),
        Entry(
            providerID: .cursor,
            displayName: "Cursor",
            baseInterval: 180,
            backoffCap: 600,
            makeProbe: { CursorProbe() }
        ),
        Entry(
            providerID: .opencodeGo,
            displayName: "OpenCode Go",
            baseInterval: 180,
            backoffCap: 600,
            makeProbe: { OpenCodeGoProbe() }
        ),
        Entry(
            providerID: .commandCode,
            displayName: "Command Code",
            baseInterval: 180,
            backoffCap: 600,
            makeProbe: { CommandCodeProbe() }
        ),
    ])
}
