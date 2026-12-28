import Testing
@testable import GQuotaKit

@Test func productionRegistryListsSevenProvidersInStableOrder() {
    let registry = ProviderRegistry.production
    #expect(registry.providerIDs == [.openai, .gemini, .claude, .copilot, .cursor, .opencodeGo, .commandCode])
    #expect(registry.configs.map(\.displayName) == ["OpenAI", "Gemini", "Claude", "Copilot", "Cursor", "OpenCode Go", "Command Code"])
}

@Test func productionRegistryClaudeUsesLongerPollInterval() {
    let claude = ProviderRegistry.production.configs.first { $0.providerID == .claude }
    #expect(claude?.baseInterval == 300)
    #expect(claude?.backoffCap == 1_800)

    let openai = ProviderRegistry.production.configs.first { $0.providerID == .openai }
    #expect(openai?.baseInterval == 180)
    #expect(openai?.backoffCap == 600)
}

@Test func productionRegistryProbesMatchConfigIDs() {
    let registry = ProviderRegistry.production
    let probes = registry.probes
    #expect(probes.map(\.providerID) == registry.providerIDs)
    #expect(probes.map(\.displayName) == registry.configs.map(\.displayName))
}

@Test func registryFiltersDisabledEntries() {
    let registry = ProviderRegistry(entries: [
        .init(
            providerID: .openai,
            displayName: "OpenAI",
            baseInterval: 180,
            backoffCap: 600,
            enabled: true,
            makeProbe: { OpenAIProbe() }
        ),
        .init(
            providerID: .gemini,
            displayName: "Gemini",
            baseInterval: 180,
            backoffCap: 600,
            enabled: false,
            makeProbe: { GeminiProbe() }
        ),
    ])

    #expect(registry.providerIDs == [.openai])
    #expect(registry.probes.map(\.providerID) == [.openai])
}

@Test func pollSessionDefaultConfigsProjectFromProductionRegistry() {
    #expect(PollSession.defaultConfigs == ProviderRegistry.production.configs)
    #expect(PollSession.defaultConfiguredProviders == ProviderRegistry.production.providerIDs)
}

@Test func presentationDefaultCatalogMatchesProductionRegistry() {
    let board = SnapshotPresentation.present(snapshots: [])
    #expect(board.panelContent == .coldStart)
    // Icon slots / a11y cold path use production catalog size implicitly via defaults.
    #expect(ProviderRegistry.production.providerIDs.count == 7)
}
