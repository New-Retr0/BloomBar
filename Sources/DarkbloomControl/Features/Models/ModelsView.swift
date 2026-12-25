import SwiftUI
import DarkbloomKit

/// The provider's minimum is a hard requirement. An estimate describes memory
/// pressure only, and is never used to forbid a download.
enum ModelGroup: String, CaseIterable, Identifiable {
    case onMac = "On this Mac"
    case available = "Available to download"
    case incompatible = "Unavailable on this Mac"

    var id: Self { self }

    static func unavailableReason(_ entry: ModelCatalogEntry, memoryGB: Double, chip: String) -> String? {
        if let minimum = entry.minRAMGB, minimum > memoryGB + 0.5 {
            return "Requires \(Int(minimum.rounded())) GB RAM"
        }
        let requirements = (entry.requiredProviderCapabilities ?? []).compactMap { capability -> Int? in
            guard capability.hasPrefix("apple_m") else { return nil }
            return Int(capability.dropFirst("apple_m".count))
        }
        if let minimum = requirements.max(),
           let token = chip.split(separator: " ").first(where: { $0.hasPrefix("M") && Int($0.dropFirst()) != nil }),
           let generation = Int(token.dropFirst()), generation < minimum {
            return "Requires Apple M\(minimum) · This Mac uses \(token)"
        }
        return nil
    }

    static func group(for entry: ModelCatalogEntry, memoryGB: Double, chip: String = "") -> Self {
        if unavailableReason(entry, memoryGB: memoryGB, chip: chip) != nil { return .incompatible }
        if entry.isLocal || entry.isWarm { return .onMac }
        return .available
    }

    static func activity(_ entry: ModelCatalogEntry, snapshot s: ProviderSnapshot) -> String {
        guard s.running else { return "Not running" }
        guard s.state.fresh && s.state.pidMatches else { return "Status unknown" }
        if s.pendingModels.contains(entry.id) { return "Loading" }
        guard entry.isWarm else { return "Not loaded" }
        if s.inferenceActive && (s.currentModel == entry.id || (s.currentModel == nil && s.warmCount == 1)) {
            return "Serving request"
        }
        if s.readyToServe && !s.inferenceActive { return "Ready · idle" }
        return "Loaded"
    }
}

struct ModelsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.compactLayout) private var compact
    @State private var showUnavailable = false
    @State private var budget: ModelMemoryBudget?
    private var memory: Double { model.earnings.machine.memoryGB }

    var body: some View {
        let entries = model.models.entries
        let groups = Dictionary(grouping: entries) { ModelGroup.group(for: $0, memoryGB: memory, chip: model.earnings.machine.chip) }
        DetailPage(model: model, title: "Models", subtitle: "\(Int(memory.rounded())) GB memory · Downloads stay inactive until you choose a model.") {
            if !compact { header }
            if let failed = model.models.failedDownload {
                Banner(tone: .caution, icon: "exclamationmark.triangle.fill", title: "Download failed · \(failed.displayName)",
                       actionTitle: "Retry") { Task { await model.models.download(failed) } }
            }
            if model.isOffHours {
                Banner(tone: .info, icon: "calendar.badge.clock", title: "Model changes wait for your next window",
                       message: AppModel.offHoursReason, actionTitle: "Open Schedule") { model.openWindow?(.schedule) }
            }
            if compact {
                Button("Browse all \(entries.count) models ↗") { model.openWindow?(.models) }
                    .buttonStyle(.link).font(.callout)
                ForEach(entries.filter { $0.isLocal || $0.isConfigured || $0.isWarm }) { entry in
                    Card { ModelRow(entry: entry, model: model, estimate: budget?.estimate([entry]), group: ModelGroup.group(for: entry, memoryGB: memory, chip: model.earnings.machine.chip)) }
                }
            } else {
                ForEach(ModelGroup.allCases) { group in
                    if let rows = groups[group], !rows.isEmpty {
                        if group == .incompatible {
                            DisclosureGroup(isExpanded: $showUnavailable) {
                                modelRows(rows, group: group)
                            } label: {
                                heading(group, count: rows.count)
                            }
                        } else {
                            heading(group, count: rows.count)
                            modelRows(rows, group: group)
                        }
                    }
                }
            }
        }
        .onAppear { budget = .sample(model) }
        .onChange(of: model.provider.lastSuccessfulRead) { _ in budget = .sample(model) }
        .onChange(of: model.maintenance.capacity) { _ in budget = .sample(model) }
        .onChange(of: model.provider.reachability) { _ in budget = .sample(model) }
        .task { await model.models.refreshIfNeeded(browsing: true) }
    }

    private func heading(_ group: ModelGroup, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            SectionTitle(group.rawValue)
            Text(String(count)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func modelRows(_ rows: [ModelCatalogEntry], group: ModelGroup) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(rows) { entry in
                    if entry.id != rows.first?.id { Divider() }
                    ModelRow(entry: entry, model: model, estimate: budget?.estimate([entry]), group: group)
                }
            }
        }
    }

    private var header: some View {
        let store = model.models
        let age = store.catalogCapturedAt.map { "Updated " + Fmt.ago($0) } ?? "Awaiting catalog"
        return HStack(spacing: 8) {
            if let error = store.catalogError {
                Label(store.catalogCapturedAt == nil ? "Catalog unavailable" : "Cached · " + age, systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.orange).help(error)
            } else {
                Text(age).foregroundStyle(.secondary)
            }
            Text("·  Auto-refresh on").foregroundStyle(.secondary)
            Spacer()
            Button { Task { await store.refresh() } } label: {
                Label("Refresh", systemImage: "arrow.clockwise").loading(store.refreshing)
            }.controlSize(.small).disabled(model.isBusy || store.refreshing)
        }.font(.callout).lineLimit(1).frame(height: 22)
    }
}

private struct ModelRow: View {
    let entry: ModelCatalogEntry
    @ObservedObject var model: AppModel
    let estimate: ModelSwitchEstimate?
    let group: ModelGroup
    @Environment(\.compactLayout) private var compact

    private var s: ProviderSnapshot { model.snapshot }
    private var locked: Bool { !model.models.verifiedCatalog || model.isBusy || s.inferenceActive || model.isOffHours }
    private var metadata: String {
        var parts = [String]()
        if let size = entry.diskBytes { parts.append(Fmt.bytes(size) + (entry.isLocal ? " on disk" : " download")) }
        if let minimum = entry.minRAMGB { parts.append("\(Int(minimum.rounded())) GB min") }
        if let quantization = entry.quantization { parts.append(quantization) }
        return parts.joined(separator: " · ")
    }

    private var status: String {
        let machine = model.earnings.machine
        if group == .incompatible {
            return ModelGroup.unavailableReason(entry, memoryGB: machine.memoryGB, chip: machine.chip) ?? group.rawValue
        }
        if group == .onMac {
            if model.provider.reachability != .ok { return "Status unknown" }
            let activity = ModelGroup.activity(entry, snapshot: s)
            guard !entry.isWarm, !s.pendingModels.contains(entry.id), let load else { return activity }
            return "\(activity) · \(load)"
        }
        if !model.models.verifiedCatalog { return "Waiting for verified catalog" }
        if let load { return load }
        if entry.minRAMGB == nil { return "Minimum memory unknown" }
        return "Meets memory minimum"
    }

    private var load: String? {
        guard let estimate, let need = estimate.neededGB else { return nil }
        return estimate.tight ? "Memory may be tight" : "≈ \(Fmt.gb(need)) to load"
    }

    private var tone: Tone {
        if group == .incompatible { return .critical }
        if group == .onMac && entry.isWarm && s.running && s.state.fresh && s.state.pidMatches && model.provider.reachability == .ok {
            return s.readyToServe ? .positive : .info
        }
        if estimate?.tight == true && !entry.isWarm { return .caution }
        return group == .available ? .info : .neutral
    }

    private var details: String {
        var lines = [entry.displayName, metadata]
        if let estimate, !entry.isWarm, group != .incompatible { lines.append(estimate.summary) }
        if !entry.capabilities.isEmpty { lines.append(entry.capabilities.joined(separator: ", ")) }
        if let requirements = entry.requiredProviderCapabilities, !requirements.isEmpty {
            lines.append("Provider requirements · " + requirements.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    information
                    if group != .incompatible, entry.id != s.primaryModelID || !entry.isLocal { actions }
                }
            } else {
                HStack(spacing: 12) {
                    information
                    Spacer(minLength: 0)
                    actions
                }
            }
        }.accessibilityElement(children: .contain)
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(entry.displayName).font(.headline).lineLimit(1).minimumScaleFactor(0.85)
                if entry.id == s.primaryModelID { Chip(text: "Primary", tone: .info) }
                else if entry.id == s.secondaryModelID { Chip(text: "Secondary", tone: .info) }
            }.frame(height: 18)
            Text(metadata).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            HStack(spacing: 6) {
                if group == .incompatible { Image(systemName: "memorychip").foregroundStyle(.red) }
                else { StatusDot(tone: tone, size: 6) }
                Text(status).foregroundStyle(tone == .neutral ? Color.secondary : tone.color)
            }.font(.callout).lineLimit(1).minimumScaleFactor(0.85).frame(height: 16)
        }
        .help(details)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if group != .incompatible {
                if !entry.isLocal && !entry.isWarm {
                    Button { Task { await model.models.download(entry) } } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                    }.disabled(model.isBusy || !model.models.verifiedCatalog)
                } else if entry.isLocal, entry.id != s.primaryModelID {
                    Button("Make primary…") { model.requestMakePrimary(entry) }.disabled(locked)
                        .help(s.inferenceActive ? "Wait for the current request to finish" : "Check this model before switching")
                    if entry.id != s.secondaryModelID {
                        Menu {
                            if s.configuredCount < 2 {
                                Button("Add as second model (experiment)…") { model.requestAddSecond(entry) }
                            } else {
                                Button("Use as second model…") { model.requestReplaceSecond(entry) }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize().disabled(locked).accessibilityLabel("More model actions")
                    }
                }
            }
            if !compact, let path = entry.localPath {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: {
                    Image(systemName: "folder")
                }.buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show in Finder")
            }
        }.controlSize(.small).fixedSize()
    }
}

struct Chip: View {
    let text: String
    var tone: Tone = .neutral
    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tone == .neutral ? Color.secondary : tone.color)
            .background(Capsule().fill((tone == .neutral ? Color.primary : tone.color).opacity(0.12)))
    }
}
