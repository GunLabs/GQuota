import AppKit
import GQuotaKit
import SwiftUI

struct MenuBarPanel: View {
    @ObservedObject var model: AppModel
    @State private var showingSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showingSettings {
                settingsHeader
            } else {
                header
            }
            Divider()

            if showingSettings {
                settingsView
            } else {
                switch model.board.panelContent {
                case .coldStart:
                    coldStartView
                case .allAuthMissing:
                    allAuthMissingView
                case .allProvidersHidden:
                    allProvidersHiddenView
                case .providers:
                    providerRows
                }
            }

            Divider()
            footer
        }
        .padding(12)
        .frame(width: 292)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("GQuota")
                .font(.system(size: 13, weight: .semibold))

            Spacer()

            Text(updatedText)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

            Button {
                model.refreshNow()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .help("立即刷新")
            .accessibilityLabel("立即刷新")
        }
    }

    private var settingsHeader: some View {
        HStack(spacing: 8) {
            Button {
                showingSettings = false
            } label: {
                Label("返回", systemImage: "chevron.left")
            }
            .buttonStyle(.borderless)
            .help("返回")
            .accessibilityLabel("返回")

            Text("设置")
                .font(.system(size: 13, weight: .semibold))

            Spacer()
        }
        .font(.system(size: 11))
    }

    private var settingsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("显示的厂商")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                ForEach(model.providerCatalog, id: \.providerID) { provider in
                    Toggle(isOn: providerBinding(for: provider.providerID)) {
                        Text(provider.displayName)
                            .font(.system(size: 12))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(provider.displayName)
                }
            }

            Divider()

            Toggle(isOn: $model.notificationsEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("系统通知")
                        .font(.system(size: 12, weight: .medium))

                    Text("额度进入危险档（>90%）时发送系统通知")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("系统通知")
        }
        .padding(.vertical, 6)
    }

    private func providerBinding(for providerID: ProviderID) -> Binding<Bool> {
        Binding(
            get: { model.isProviderEnabled(providerID) },
            set: { model.setProviderEnabled(providerID, enabled: $0) }
        )
    }

    private var allProvidersHiddenView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("所有厂商均已隐藏")
                .font(.system(size: 12, weight: .semibold))

            Text("可在设置中重新开启需要显示的厂商")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var coldStartView: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)

            Text("首次检测中…")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .accessibilityLabel("首次检测中")
        }
        .padding(.vertical, 8)
    }

    private var allAuthMissingView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(SnapshotPresentation.allAuthMissingTitle)
                .font(.system(size: 12, weight: .semibold))

            Text(SnapshotPresentation.allAuthMissingHint)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var providerRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(model.board.providerRows, id: \.providerID) { row in
                ProviderRow(presentation: row)
            }
        }
    }

    private var footer: some View {
        HStack {
            if !showingSettings {
                Button {
                    showingSettings = true
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
                .help("设置")
            }

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Label("退出", systemImage: "xmark.circle")
            }
            .help("退出")
        }
        .font(.system(size: 11))
        .buttonStyle(.borderless)
    }

    private var updatedText: String {
        guard let lastUpdated = model.lastUpdated else {
            return "尚未更新"
        }

        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "\(formatter.localizedString(for: lastUpdated, relativeTo: Date())) 更新"
    }
}
