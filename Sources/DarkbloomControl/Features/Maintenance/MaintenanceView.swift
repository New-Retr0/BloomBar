import SwiftUI
import DarkbloomKit

struct MaintenanceView: View {
    @ObservedObject var model: AppModel
    @State private var confirmUpdate = false
    @State private var confirmTune = false
    /// 0 = automatic (the provider chooses).
    @State private var concurrencyChoice = 0
    @State private var slotsChoice = 3
    @State private var limitsLoaded = false
    private var m: MaintenanceStore { model.maintenance }
    private var s: ProviderSnapshot { model.snapshot }
    private var locked: Bool { model.isBusy || s.inferenceActive }

    var body: some View {
        DetailPage(model: model, title: "Maintenance", subtitle: "Check for updates, test memory and adjust limits.") {
            releaseSection
            capacitySection
            servingLimitsSection
            tuningSection
            if let lab = m.mlxfast { mlxSection(lab) }
            filesSection
        }
        .task { await m.probeLabs() }
        .onAppear { syncLimitsFromProvider() }
        .onChange(of: s.maxConcurrency) { _ in if !limitsLoaded { syncLimitsFromProvider() } }
        .confirmationDialog("Install the signed provider update?", isPresented: $confirmUpdate, titleVisibility: .visible) {
            Button("Install when safe") { Task { await m.installUpdate() } }
        } message: { Text("The provider drains active requests, installs only the vendor-signed release, verifies it, and restores the last known-good state if anything fails.") }
        .confirmationDialog("Run the concurrency tuner?", isPresented: $confirmTune, titleVisibility: .visible) {
            Button("Take the provider offline and tune") { if let id = s.primaryModelID { Task { await m.runTuning(modelID: id) } } }
        } message: { Text("The provider goes offline for 5–10 minutes. It finishes requests, tests widths 1, 2, 4, 6 and 8, then restarts. Request earnings pause. You cannot cancel. Failure restores previous settings.") }
    }

    // MARK: Provider release

    private var releaseSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle("Provider release")
            Card {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    KeyValueRow(key: "Installed", value: m.release.installedVersion ?? Fmt.dash)
                    KeyValueRow(key: "Latest signed release", value: m.release.latestVersion ?? Fmt.dash,
                                tone: m.release.state == .available ? .info : nil)
                    KeyValueRow(key: "Checked", value: Fmt.ago(m.release.checkedAt))
                    HStack {
                        Button("Check now") { Task { await m.checkForUpdate() } }.disabled(model.isBusy)
                        if m.release.state == .available {
                            Button("Install update…") { confirmUpdate = true }.bloomButton(primary: true).disabled(locked)
                        }
                    }.controlSize(.small)
                    if let notes = m.release.notes, m.release.state == .available, !notes.isEmpty {
                        Text(String(notes.prefix(400))).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: Capacity

    private var capacitySection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle("Capacity & readiness")
            Text("Check whether a model can load after restart.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            CouldRunCard(model: model)
            providerCheck
        }
    }

    /// The provider's own check: only meaningful for the model that will be served, so it's offered for that
    /// model only, and a result about anything else is explained instead of shown.
    @ViewBuilder private var providerCheck: some View {
        let name = model.setup.targetName
        HStack(spacing: Theme.Space.s) {
            Button("Check \(name)") { Task { await model.setup.checkCapacity() } }
                .controlSize(.small).disabled(model.isBusy)
            Button { Task { await m.toggleMemory() } } label: {
                Text(m.memoryVisible ? "Hide memory use" : "Show memory use").frame(width: 120, alignment: .leading)
            }
                .buttonStyle(.link).font(.system(size: 12))
        }
        switch model.setup.capacityOutcome {
        case .notRun:
            EmptyView()
        case .needsModelDownloaded(let modelName):
            Banner(tone: .neutral, icon: "arrow.down.circle", title: "\(modelName) isn't downloaded yet",
                   message: "Download the model before checking capacity.",
                   actionTitle: "Go to Models") { model.openWindow?(.models) }
        case .aboutAnotherModel(let checked, let expected):
            Banner(tone: .neutral, icon: "questionmark.circle", title: "That result wasn't about \(expected)",
                   message: "The provider tested \(checked) instead, so there's nothing to show for your model.")
        case .passed(let report), .failed(let report), .notJudged(let report):
            CapacityCard(report: report)
        }
        if m.memoryVisible {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if let memory = m.memory {
                    MemoryUsersCard(report: memory, line: CapacityLine.parse(m.capacity?.capacityLine),
                                    isRefreshing: m.isSamplingMemory) { Task { await m.refreshMemory() } }
                } else {
                    HStack(spacing: 6) { BrailleSpinner(size: 12); Text("Checking memory…").font(.system(size: 12)).foregroundStyle(.secondary) }
                }
            }
            .id(DetailsAnchor.memoryUsage.rawValue)
        }
    }

    // MARK: Serving limits

    private static let concurrencyChoices = [0, 2, 4, 6, 8]
    private var concurrencyOptions: [Int] {
        let saved = s.maxConcurrency ?? 0
        return Array(Set(Self.concurrencyChoices + [saved, concurrencyChoice])).sorted()
    }
    private var limitsChanged: Bool {
        concurrencyChoice != (s.maxConcurrency ?? 0) || slotsChoice != (s.maxModelSlots ?? 3)
    }
    private func syncLimitsFromProvider() {
        concurrencyChoice = s.maxConcurrency ?? 0
        slotsChoice = s.maxModelSlots ?? 3
        limitsLoaded = s.maxConcurrency != nil || s.maxModelSlots != nil || s.running
    }

    private var servingLimitsSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle("Serving limits")
            Card {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Picker("Requests per model", selection: $concurrencyChoice) {
                        ForEach(concurrencyOptions, id: \.self) { n in Text(n == 0 ? "Automatic" : "\(n)").tag(n) }
                    }
                    Text("Automatic lets the provider choose. Higher limits can slow individual replies.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Divider().opacity(0.4)
                    Picker("Loaded models", selection: $slotsChoice) {
                        ForEach([1, 2, 3, 4], id: \.self) { Text("\($0)").tag($0) }
                    }
                    Text("Extra models use more memory and may prevent startup.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Save…") {
                            let concurrency = concurrencyChoice == 0 ? nil : concurrencyChoice
                            let slots = slotsChoice
                            model.confirmation = Confirmation(
                                title: "Save serving limits?",
                                message: "Requests at once: \(concurrency.map(String.init) ?? "Automatic"). Models kept loaded: \(slots). This only writes the provider's settings. Nothing restarts now, and the previous file is kept beside it. They apply the next time the provider starts.",
                                confirmLabel: "Save") { await m.saveServingLimits(concurrency: concurrency, slots: slots) }
                        }
                        .controlSize(.small).disabled(!limitsChanged || model.isBusy)
                        Button("Revert") { syncLimitsFromProvider() }.buttonStyle(.link).font(.system(size: 12)).disabled(!limitsChanged || model.isBusy)
                    }
                }
            }
            if m.limitsPendingRestart {
                Banner(tone: .info, icon: "arrow.triangle.2.circlepath", title: "Saved. These apply when the provider restarts",
                       message: "Nothing has changed on the running provider yet. Restarting drains requests first, then runs the cold-capacity check.",
                       actionTitle: "Restart…") { model.requestRestart() }
            }
        }
    }

    // MARK: Tuning

    private var tuningSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle("Concurrency")
            Card {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    KeyValueRow(key: "Current width", value: s.maxConcurrency.map(String.init) ?? "Automatic")
                    if let profile = m.tuning.first(where: { $0.modelID == s.primaryModelID }) {
                        KeyValueRow(key: "Last tuned", value: "Width \(profile.selectedWidth) · \(Fmt.ago(profile.measuredAt))")
                        Text(profile.reason).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Button("Tune \(Fmt.model(s.primaryModelID))…") { confirmTune = true }
                        .controlSize(.small).disabled(locked || !s.running || model.isOffHours)
                    if model.isOffHours {
                        Text(AppModel.offHoursReason).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Tuning takes the provider offline to find the lowest limit within 5% of peak throughput.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: Optional labs

    private func mlxSection(_ lab: MLXFastProbe.Result) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle("MLX.fast lab")
            Card {
                VStack(spacing: 6) {
                    KeyValueRow(key: "Local checkout", value: lab.localCommit ?? "Not a git checkout")
                    KeyValueRow(key: "Latest benchmark", value: lab.benchmark ?? Fmt.dash)
                    Text("Benchmark-only. Challenge code is never injected into the signed provider.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle("Files")
            HStack {
                Button("Metrics folder") { NSWorkspace.shared.open(model.paths.supportDirectory) }
                if let root = model.paths.root { Button("Control folder") { NSWorkspace.shared.open(root) } }
            }.controlSize(.small)
        }
    }
}

private struct CapacityCard: View {
    let report: CapacityReport
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack {
                    Chip(text: admissionText, tone: admissionTone)
                    if let checked = report.diagnostic?.checkedAt { Text("Checked \(Fmt.ago(Date(timeIntervalSince1970: checked)))").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                if let available = MemoryInfo.roughlyAvailableGB() {
                    KeyValueRow(key: "Free or reclaimable now", value: String(format: "%.2f GiB", available))
                }
                if let reserve = report.reserveGb, let fraction = report.capFraction {
                    KeyValueRow(key: "System reserve at \(Int((fraction * 100).rounded()))% cap", value: String(format: "%.2f GiB", reserve))
                }
                if let required = report.requiredGb ?? CapacityLine.parse(report.capacityLine)?.neededGB {
                    KeyValueRow(key: "Model and working memory", value: String(format: "%.1f GiB", required))
                }
                if let line = report.capacityLine { Text(line).font(.system(size: 12)) }
                if let rec = report.recommendation, !rec.isEmpty {
                    Label(rec, systemImage: "lightbulb").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let p = report.pressureSource, p.kind != "docker_configuration" {
                    Divider()
                    KeyValueRow(key: "Virtual machine", value: p.label ?? p.kind ?? Fmt.dash)
                    if let rss = p.rssGb { KeyValueRow(key: "Resident now", value: String(format: "%.1f GB", rss)) }
                    if let cfg = p.configuredGb { KeyValueRow(key: "Configured ceiling", value: String(format: "%.0f GB", cfg)) }
                    if p.configuredAllocationConstrainsAdmission == true {
                        KeyValueRow(key: "Constrains a cold start", value: p.configuredAllocationShortfallGb.map { String(format: "Yes, by %.1f GB", $0) } ?? "Yes", tone: .caution)
                    }
                }
                if let ops = report.operations {
                    Divider()
                    if ops.coldRestartHeadroomOnly == true {
                        Label("This model is already loaded. Check Overview for live serving health.", systemImage: "info.circle")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    if ops.preventsSleep == true { KeyValueRow(key: "Prevents sleep", value: "Yes") }
                    if ops.loginRequiredAfterReboot == true { KeyValueRow(key: "After a reboot", value: "Sign in at the Mac to recover", tone: .caution) }
                    if let note = ops.note { Text(note).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
        }
    }
    private var admissionText: String {
        if report.operations?.coldRestartHeadroomOnly == true { return "Model loaded" }
        return switch report.diagnostic?.admission { case "pass", "fits": "Fits"; case "fail": "Doesn't fit"; case "error": "Check failed"; default: "Not judged" }
    }
    private var admissionTone: Tone {
        if report.operations?.coldRestartHeadroomOnly == true { return .neutral }
        return switch report.diagnostic?.admission { case "pass", "fits": .positive; case "fail", "error": .caution; default: .neutral }
    }
}

/// Catalog models that meet the vendor's minimum RAM for this Mac. Static facts only: the provider's own
/// check decides whether a model will actually load right now.
private struct CouldRunCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let machine = model.earnings.machine
        let plan = CapacityPlanner.runnable(catalog: model.models.entries, physicalGB: machine.memoryGB)
        let targetID = model.setup.targetModelID
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Caption("Catalog models that could run on this Mac")
                Text(memoryLine(machine))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(plan.runnable) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(entry.displayName).font(.system(size: 12, weight: entry.id == targetID ? .semibold : .regular))
                        if entry.id == targetID { Chip(text: "Yours", tone: .info) }
                        if entry.isLocal { Chip(text: "Downloaded", tone: .neutral) }
                        Spacer(minLength: 4)
                        Text(needs(entry)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
                if !plan.needsMoreRAM.isEmpty {
                    let biggest = plan.needsMoreRAM.compactMap(\.minRAMGB).max()
                    Text("\(plan.needsMoreRAM.count) more catalog model\(plan.needsMoreRAM.count == 1 ? " needs" : "s need") more RAM than this Mac has\(biggest.map { " (up to \(Int($0)) GB)" } ?? ""), so they're not listed.")
                        .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func needs(_ e: ModelCatalogEntry) -> String {
        [e.estimatedMemoryGB.map { String(format: "~%.0f GB", $0) }, e.minRAMGB.map { "min \(Int($0)) GB RAM" }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func memoryLine(_ machine: MachineInfo) -> String {
        let total = "\(machine.chip) · \(Int(machine.memoryGB.rounded())) GB"
        guard let free = MemoryInfo.roughlyAvailableGB() else { return total }
        return "\(total). Roughly \(Int(free.rounded())) GB is free or reclaimable right now; the provider counts less, so its check below is the authority."
    }
}
