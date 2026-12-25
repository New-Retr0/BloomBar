import SwiftUI
import DarkbloomKit

/// The provider's minimum is a hard requirement. An estimate describes memory
/// pressure only, and is never used to forbid a download.
enum ModelGroup: String, CaseIterable, Identifiable {
    case onMac = "On this Mac"
    case available = "Available to run"
    case downloadOnly = "Download only"
    case incompatible = "Needs more memory"

    var id: Self { self }

    static func group(for entry: ModelCatalogEntry, memoryGB: Double) -> Self {
        if let minimum = entry.minRAMGB, minimum > memoryGB + 0.5 { return .incompatible }
        if entry.isLocal || entry.isWarm { return .onMac }
        return ModelKey.key(forModelID: entry.id) == nil ? .downloadOnly : .available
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
    private var memory: Double { model.earnings.machine.memoryGB }

    var body: some View {
        let entries = model.models.entries
        let groups = Dictionary(grouping: entries) { ModelGroup.group(for: $0, memoryGB: memory) }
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
                    Card { ModelRow(entry: entry, model: model, group: ModelGroup.group(for: entry, memoryGB: memory)) }
                }
            } else {
                ForEach(ModelGroup.allCases) { group in
                    if let rows = groups[group], !rows.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            SectionTitle(group.rawValue)
                            Text(String(rows.count)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Card {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(rows) { entry in
                                    if entry.id != rows.first?.id { Divider() }
                                    ModelRow(entry: entry, model: model, group: group)
                                }
                            }
                        }
                    }
                }
            }
        }
        .task { await model.models.refreshIfNeeded() }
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
            Text("·  Auto every 15 min").foregroundStyle(.secondary)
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
    let group: ModelGroup
    @Environment(\.compactLayout) private var compact

    private var s: ProviderSnapshot { model.snapshot }
    private var key: ModelKey? { ModelKey.key(forModelID: entry.id) }
    private var locked: Bool { model.isBusy || s.inferenceActive || model.isOffHours }
    private var metadata: String {
        var parts = [String]()
        if let size = entry.diskBytes { parts.append(Fmt.bytes(size) + (entry.isLocal ? " on disk" : " download")) }
        if let minimum = entry.minRAMGB { parts.append("\(Int(minimum.rounded())) GB min") }
        if let quantization = entry.quantization { parts.append(quantization) }
        return parts.joined(separator: " · ")
    }

    private var status: String {
        if group == .incompatible { return "Requires \(Int(entry.minRAMGB ?? 0)) GB RAM" }
        if group == .onMac {
            if model.provider.reachability != .ok { return "Status unknown" }
            return ModelGroup.activity(entry, snapshot: s)
        }
        if key == nil && !model.models.verifiedCatalog { return "Waiting for verified catalog" }
        if let need = entry.estimatedMemoryGB, need + 8 > model.earnings.machine.memoryGB { return "May exceed available memory" }
        if entry.minRAMGB == nil { return "Minimum memory unknown" }
        return key == nil ? "Activation unavailable in BloomBar" : "Meets memory minimum"
    }

    private var tone: Tone {
        if group == .incompatible { return .critical }
        if group == .onMac && entry.isWarm && s.running && s.state.fresh && s.state.pidMatches && model.provider.reachability == .ok {
            return s.readyToServe ? .positive : .info
        }
        if let need = entry.estimatedMemoryGB, need + 8 > model.earnings.machine.memoryGB { return .caution }
        return group == .available ? .info : .neutral
    }

    private var details: String {
        var lines = [entry.displayName, metadata]
        if let estimate = entry.estimatedMemoryGB { lines.append(String(format: "Estimated memory %.1f GB", estimate)) }
        if !entry.capabilities.isEmpty { lines.append(entry.capabilities.joined(separator: ", ")) }
        if key == nil { lines.append("BloomBar can’t activate this model.") }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    information
                    if group != .incompatible, key != nil, entry.id != s.primaryModelID || !entry.isLocal { actions }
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
                if group == .onMac && key == nil { Text("·  Download only").foregroundStyle(.secondary) }
            }.font(.callout).lineLimit(1).minimumScaleFactor(0.85).frame(height: 16)
        }
        .help(details)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if group != .incompatible {
                if !entry.isLocal && !entry.isWarm {
                    if key == nil {
                        Menu("Download…") {
                            Button("Download only · " + Fmt.bytes(entry.totalSizeBytes)) { Task { await model.models.download(entry) } }
                        }.disabled(model.isBusy || !model.models.verifiedCatalog).fixedSize()
                    } else {
                        Button { Task { await model.models.download(entry) } } label: {
                            Label("Download", systemImage: "arrow.down.circle")
                        }.disabled(model.isBusy)
                    }
                } else if let key, entry.isLocal, entry.id != s.primaryModelID {
                    Button("Make primary…") { model.requestMakePrimary(key) }.disabled(locked)
                        .help(s.inferenceActive ? "Wait for the current request to finish" : "Check this model before switching")
                    if entry.id != s.secondaryModelID {
                        Menu {
                            if s.configuredCount < 2 {
                                Button("Add as second model (experiment)…") { model.requestAddSecond(key) }
                            } else {
                                Button("Use as second model…") { model.requestReplaceSecond(key) }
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
