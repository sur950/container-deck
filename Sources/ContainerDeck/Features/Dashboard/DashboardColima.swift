import SwiftUI
import DeckCore

/// The Colima numbers for the Dashboard. Read only, a light poll while the Dashboard is on screen.
@MainActor
@Observable
final class DashboardColima {
    private(set) var isInstalled = ColimaClient().isInstalled
    private(set) var summary: ColimaSummary?
    private(set) var hasLoaded = false

    func load() async {
        let client = ColimaClient()
        isInstalled = client.isInstalled
        summary = await client.summary()
        hasLoaded = true
    }
}

extension DashboardView {
    /// All, Apple or Colima. Only shown when Colima is installed.
    var runtimePicker: some View {
        Picker("Runtime", selection: Binding(get: { runtime }, set: { runtimeRaw = $0.rawValue })) {
            ForEach(DashboardRuntime.allCases) { item in Text(item.title).tag(item) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 260)
        .help("Show Apple container, Colima, or both")
    }

    /// The Colima VM. `compact` is the smaller one beside the Apple card in the All view.
    func colimaCard(compact: Bool = false) -> some View {
        let summary = colima.summary
        return Card {
            HStack(alignment: .center, spacing: compact ? 12 : 16) {
                IconBadge(.colima, size: compact ? 36 : 40)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(summary?.profileTitle ?? "Colima").font(.headline)
                        if let summary {
                            Pill(summary.isRunning ? "Running" : "Stopped", tint: summary.isRunning ? DS.running : DS.stopped)
                        } else {
                            Pill("No VM", tint: DS.warning)
                        }
                    }
                    Text(colimaLine)
                        .font(.callout)
                        .foregroundStyle(DS.textSecondary)
                }
                Spacer(minLength: 12)
                Button { state.selection = .colima } label: { DeckLabel(compact ? "Open" : "Open Colima", icon: .colima) }
                    .controlSize(.large)
            }
        }
    }

    private var colimaLine: String {
        guard let summary = colima.summary else { return "Start a VM from the Colima screen to run Docker containers." }
        guard summary.isRunning else { return "The VM is stopped." }
        let memory = ByteCountFormatter.string(fromByteCount: Int64(summary.memoryBytes), countStyle: .binary)
        return "\(summary.cpus) CPUs, \(memory) memory"
    }

    /// Tiles for the Colima view and the extra tile in the All view.
    @ViewBuilder
    var colimaTiles: some View {
        let summary = colima.summary ?? .empty
        let ready = colima.summary?.isRunning == true
        tileButton(.colima) {
            MetricTile(title: "Colima containers", value: ready ? DashboardCounts.count(summary.containersRunning) : "-",
                       subtitle: ready ? summary.containersSubtitle : "VM stopped", icon: .colima, tint: DS.running)
        }
        if runtime == .colima {
            tileButton(.colima) {
                MetricTile(title: "Images", value: ready ? DashboardCounts.count(summary.images) : "-", icon: .images)
            }
            tileButton(.colima) {
                MetricTile(title: "Volumes", value: ready ? DashboardCounts.count(summary.volumes) : "-", icon: .volumes)
            }
            tileButton(.colima) {
                MetricTile(title: "Networks", value: ready ? DashboardCounts.count(summary.networks) : "-", icon: .networks)
            }
        }
    }

    /// Running containers in Colima, like the Apple list.
    var colimaRunningCard: some View {
        let running = colima.summary?.running ?? []
        return Card("Running in Colima", icon: .containers) {
            if running.isEmpty {
                Text(colima.summary?.isRunning == true ? "No containers are running." : "Start the VM to run containers.")
                    .font(.callout)
                    .foregroundStyle(DS.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(running) { container in
                        HStack(spacing: 10) {
                            Pill("Running", tint: DS.running)
                            Text(container.name).fontWeight(.medium)
                            Text(container.image).font(.callout).foregroundStyle(DS.textSecondary).lineLimit(1)
                            Spacer()
                            Text(container.ports.map(\.text).joined(separator: ", "))
                                .font(.callout.monospaced())
                                .foregroundStyle(DS.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }
}
