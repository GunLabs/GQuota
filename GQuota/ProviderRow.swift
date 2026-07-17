import GQuotaKit
import SwiftUI

struct ProviderRow: View {
    let presentation: ProviderRowPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if presentation.windowRows.count > 1 {
                Text(presentation.providerName)
                    .font(.system(size: 13, weight: .semibold))

                ForEach(Array(presentation.windowRows.enumerated()), id: \.offset) { _, row in
                    windowSection(row)
                }
            } else if let row = presentation.windowRows.first {
                singleWindowHeader(row)
                ProgressView(value: row.progressValue)
                    .tint(color(for: row))
                    .controlSize(.small)
                    .accessibilityHidden(true)

                if let detailText = row.detailText {
                    Text(detailText)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 8) {
                    Text(presentation.providerName)
                        .font(.system(size: 13, weight: .semibold))

                    Spacer(minLength: 8)

                    Text(presentation.fallbackStatusText)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let detailText = presentation.fallbackDetailText {
                    Text(detailText)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
    }

    @ViewBuilder
    private func singleWindowHeader(_ row: WindowRowPresentation) -> some View {
        HStack(spacing: 8) {
            Text(presentation.providerName)
                .font(.system(size: 13, weight: .semibold))

            Spacer(minLength: 8)

            Text(row.statusText)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(color(for: row))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func windowSection(_ row: WindowRowPresentation) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(row.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                Text(row.statusText)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(color(for: row))
                    .lineLimit(1)
            }

            ProgressView(value: row.progressValue)
                .tint(color(for: row))
                .controlSize(.small)
                .accessibilityHidden(true)

            if let detailText = row.detailText {
                Text(detailText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }

    private func color(for row: WindowRowPresentation) -> Color {
        guard row.usesSeverityColor else { return .secondary }

        let rgb = row.tier.colorRGB
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}
