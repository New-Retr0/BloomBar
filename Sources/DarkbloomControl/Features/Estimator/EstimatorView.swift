import SwiftUI
import DarkbloomKit

/// Revenue estimator: which model earns most for machines like this one, what that adds up to at the hours you'd run,
/// and this Mac's own tracked hours and revenue. Every assumption is printed next to the number it affects.
struct EstimatorView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var est: EstimatorStore
    @Environment(\.compactLayout) private var compact

    init(model: AppModel) {
        self.model = model
        _est = ObservedObject(wrappedValue: model.estimator)
    }

    var body: some View {
        DetailPage(model: model, title: "Estimator",
                   subtitle: "Requests plus the historical base reward, before costs.") {
            if est.peer == nil {
                NoPeerDataCard(est: est)
            } else {
                MachineCard(est: est)
                EstimateCard(est: est, compact: compact)
                BaseRewardCard(model: model, est: est, compact: compact)
                BreakdownCard(est: est, limit: compact ? 4 : 12, compact: compact)
                ServingCard(est: est, compact: compact)
                TrackedCard(est: est, compact: compact)
                if !compact { DisclosureGroup("Compare chips") { LeagueCard(est: est, limit: 9) } }
                if compact {
                    Button("Full estimator ↗") { model.openWindow?(.estimator) }.buttonStyle(.link).font(.system(size: 12))
                } else {
                    OverTimeCard(est: est)
                    DisclosureGroup("Estimate assumptions") { ReadingNotes(est: est) }
                }
                FreshnessRow(est: est)
            }
        }
    }
}

private func shortChip(_ chip: String) -> String { chip.replacingOccurrences(of: "Apple ", with: "") }

// MARK: - This Mac

private struct MachineCard: View {
    @ObservedObject var est: EstimatorStore
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Caption(est.isThisMac ? "This Mac" : "Comparing another chip")
                        Text("\(est.chip)\(est.memoryGB > 0 ? " · \(Int(est.memoryGB.rounded())) GB" : "")").font(.system(size: 14, weight: .semibold))
                    }
                    Spacer()
                    if !est.isThisMac {
                        Menu {
                            ForEach(EstimatorStore.memoryChoices, id: \.self) { gb in
                                Button("\(Int(gb)) GB") { est.memoryOverride = gb }
                            }
                        } label: { Text("Memory") }
                        .menuStyle(.borderlessButton).fixedSize().help("Memory to assume for this chip")
                    }
                    Menu {
                        Button("This Mac (\(est.machine.chip))") { est.chipOverride = nil }
                        Divider()
                        ForEach(est.peer?.chips ?? [], id: \.self) { chip in Button(chip) { est.chipOverride = chip } }
                    } label: { Text("Chip") }
                    .menuStyle(.borderlessButton).fixedSize().help("Compare another chip")
                }
                if est.isThisMac {
                    if let tier = est.baseTier {
                        Text("Historical base · \(tier.minGB) GB+ · up to \(Fmt.usd(tier.monthlyUSD))/month").help(Fmt.fullUSD(tier.monthlyUSD) + " / month")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 6) {
                        Image(systemName: est.servingModelID == nil ? "pause.circle" : "bolt.circle.fill")
                            .foregroundStyle(est.servingModelID == nil ? Color.secondary : Color.green)
                        Text(est.servingModelID.map { "Loaded here: \(Fmt.model($0))" } ?? "No model loaded")
                            .font(.system(size: 12))
                    }
                }
            }
        }
    }
}

// MARK: - The estimate: base reward + requests

private struct EstimateCard: View {
    @ObservedObject var est: EstimatorStore
    let compact: Bool

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                let e = est.estimate
                let title = "Estimated revenue · " + Fmt.model(est.modelID)
                Caption(title).lineLimit(1).help(title)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Fmt.usd(e?.typicalMonthlyUSD))
                        .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                        .minimumScaleFactor(0.6).help(Fmt.fullUSD(e?.typicalMonthlyUSD) + " / month")
                    Text("/ month, estimated").font(.system(size: 13)).foregroundStyle(.secondary)
                }.lineLimit(1).frame(height: 37)
                VStack(spacing: 5) {
                    moneyRow("Historical base (up to)", e?.baseMonthlyUSD)
                    moneyRow(est.usingMeasuredRate ? "Requests, this Mac" : "Requests, peers", e?.usageTypicalMonthlyUSD)
                    moneyRow("Requests, high estimate", e?.usageUpperMonthlyUSD)
                }
                if let e, e.baseMonthlyUSD > 0 {
                    Text("\(Fmt.usd(e.floorMonthlyUSD))–\(Fmt.usd(e.upperMonthlyUSD)) with the full base reward.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                        .help(Fmt.fullUSD(e.floorMonthlyUSD) + " – " + Fmt.fullUSD(e.upperMonthlyUSD))
                }
                if !est.isThisMac {
                    Note(icon: "info.circle", tone: .neutral,
                         text: est.memoryGB > 0
                            ? "Assumes \(Int(est.memoryGB.rounded())) GB. Change Memory to update the base reward and model list."
                            : "Choose Memory to include a base reward.")
                }
                sourceNote(e?.usage)
                Divider().opacity(0.4)
                HStack {
                    Text("Hours online").font(.system(size: 12))
                    Spacer()
                    Text("\(Int(est.hoursPerDay)) h / day").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                }
                Slider(value: $est.hoursPerDay, in: 1...24, step: 1).accessibilityLabel("Hours per day")
                VStack(spacing: 5) {
                    moneyRow("Per day", e?.typicalPerDayUSD)
                    moneyRow("Per week", e?.typicalPerWeekUSD)
                    moneyRow("Per year", e?.typicalPerYearUSD)
                }
                Text("Assumes steady demand. Actual uptime and rewards vary.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // The explanatory text changes between this Mac and peer estimates. Reserve
    // its lines so the slider and every model button below it stay put.
    private func sourceNote(_ usage: UsageEstimate?) -> some View {
        let text: String
        let detail: String
        if let sample = est.measuredRate {
            let rate = sample.usdPerHour
            let hours = String(format: "%.0f", sample.hours)
            let warning = sample.hours < 48 ? " Short sample." : ""
            text = "Measured \(Fmt.usd(rate))/h over \(hours) h · \(Fmt.usd(rate * 24))/day.\(warning)"
            detail = Fmt.fullUSD(rate) + "/h · " + Fmt.fullUSD(rate * 24) + "/day"
                + (est.peerUsage.map { "\nPeer median " + Fmt.fullUSD($0.typicalPerDay) + "/day" } ?? "")
        } else if let usage, let low = usage.lowPerDay, let high = usage.highPerDay {
            text = "\(usage.daysObserved)-day average. Daily medians ranged from \(Fmt.usd(low)) to \(Fmt.usd(high))."
            detail = Fmt.fullUSD(low) + " – " + Fmt.fullUSD(high) + " / day"
        } else {
            text = usage == nil ? "No peer data. Choose another model below." : "One day of peer data. Estimates may change."
            detail = text
        }
        return Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
            .lineLimit(compact ? 2 : 1, reservesSpace: true).minimumScaleFactor(0.85).help(detail)
    }
}

private func moneyRow(_ title: String, _ amount: Double?, suffix: String = "") -> some View {
    KeyValueRow(key: title, value: Fmt.usd(amount) + suffix)
        .lineLimit(1).monospacedDigit().minimumScaleFactor(0.8)
        .help(Fmt.fullUSD(amount) + suffix)
}

// MARK: - The base reward

private struct BaseRewardCard: View {
    @ObservedObject var model: AppModel
    @ObservedObject var est: EstimatorStore
    let compact: Bool

    var body: some View {
        if est.isThisMac, let tier = est.baseTier {
            let blockers = est.baseBlockers
            Card {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    HStack {
                        Caption("Base reward")
                        Spacer()
                        Chip(text: blockers.isEmpty ? "Checks passed" : "Check setup", tone: blockers.isEmpty ? .positive : .caution)
                    }
                    Text("\(Fmt.usd(tier.monthlyUSD)) a month for \(tier.minGB) GB and up — about \(Fmt.usd(tier.monthlyUSD / 30)) a day, paid in 5-minute slices.")
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        .help(Fmt.fullUSD(tier.monthlyUSD) + " / month · " + Fmt.fullUSD(tier.monthlyUSD / 30) + " / day")
                    Text("Historical estimate. The current reward policy may differ.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if blockers.isEmpty {
                        Note(icon: "checkmark.circle", tone: .neutral, text: "Local checks passed. Network eligibility is unconfirmed.")
                    } else {
                        ForEach(Array(blockers.enumerated()), id: \.offset) { _, condition in
                            Note(icon: "exclamationmark.triangle", tone: .caution, text: BaseReward.explain(condition))
                        }
                    }
                    if !compact {
                        DisclosureGroup("Historical eligibility rules") {
                            need("A model loaded and healthy. Which one doesn't matter.")
                            need("Connected at least 90% of the period. Credit rises from nothing at 90% to full at 100%, so a short restart or a model switch usually costs a whole period.")
                            need("macOS 27 or later with Apple's app check approved, and a linked Darkbloom account.")
                            need("Memory pressure under 0.8. Darkbloom withholds the reward at 0.8 or above. The app can't see that value; big apps like Docker raise it.")
                        }
                        Button("What's using my memory?") { model.open(.memoryUsage) }.buttonStyle(.link).font(.system(size: 12))
                        Text("Shared funding can reduce payments. \(BaseReward.sourceNote)")
                            .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func need(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("•").foregroundStyle(.secondary)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - The breakdown by model

private struct BreakdownCard: View {
    @ObservedObject var est: EstimatorStore
    let limit: Int
    let compact: Bool

    var body: some View {
        let ranked = est.rankedWithData
        let shown = Array(ranked.prefix(limit))
        let peak = max(shown.compactMap(\.upperPerDay).max() ?? 0, shown.compactMap(\.typicalPerDay).max() ?? 0, 0.000_001)
        let chip = shortChip(est.chip)
        let tied = est.tiedForFirst
        let leader = est.leader?.modelID
        let unranked = est.withoutData.count
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Caption("Request estimates · \(chip)")
                Text("Peer medians, excluding base rewards. Lighter bars show the average per loaded Mac. Select a model to compare.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if shown.isEmpty {
                    Text("No \(chip) machine has earned from any model that could run here in the last day.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                ForEach(shown) { row in
                    ModelRowButton(est: est, row: row, peak: peak, isLeader: leader == row.modelID,
                                   isTied: tied.count > 1 && tied.contains { $0.modelID == row.modelID })
                }
                if tied.count > 1 {
                    Note(icon: "equal.circle", tone: .neutral,
                         text: "\(tied.count) models are within a few cents a day of each other for \(chip). Which one you run barely changes the total — the base reward is the larger part.")
                }
                if unranked > 0 {
                    Text("\(unranked) more could run here, but no \(chip) machine earned from them, so there's nothing to compare.")
                        .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
                Text("Small samples vary. Selecting a model here only changes the estimate.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ModelRowButton: View {
    @ObservedObject var est: EstimatorStore
    let row: ModelComparisonRow
    let peak: Double
    let isLeader: Bool
    let isTied: Bool

    var body: some View {
        let selected = row.modelID == est.modelID
        let typical = row.typicalPerDay ?? 0
        let monthly = est.estimate(for: row).usageTypicalMonthlyUSD ?? 0
        let detail = Fmt.model(row.modelID) + "\n" + Fmt.fullUSD(typical) + " / day · " + Fmt.fullUSD(monthly) + " / month"
            + (row.upperPerDay.map { "\nUpper estimate " + Fmt.fullUSD($0) + " / day" } ?? "")
        Button { est.selectedModel = row.modelID } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Fmt.model(row.modelID)).font(.system(size: 13, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    Text("\(Fmt.usd(typical)) / day").font(.system(size: 13, weight: .semibold)).monospacedDigit().fixedSize()
                }
                if hasBadges { HStack(spacing: 4) { badges } }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        if let upper = row.upperPerDay, upper > typical {
                            RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.22))
                                .frame(width: max(2, geo.size.width * CGFloat(upper / peak)))
                        }
                        RoundedRectangle(cornerRadius: 2).fill(row.isThinSample ? Color.secondary.opacity(0.4) : Color.accentColor)
                            .frame(width: max(2, geo.size.width * CGFloat(typical / peak)))
                    }
                }.frame(height: 4)
                Text(detailLine(monthly: monthly)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(selected ? 0.08 : 0.0)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5))
            .opacity(row.isThinSample ? 0.8 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .help(detail)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    private func detailLine(monthly: Double) -> String {
        var text = "≈ \(Fmt.usd(monthly)) / month · \(Int(est.hoursPerDay)) h/day"
        if let upper = row.upperPerDay, upper > (row.typicalPerDay ?? 0) * 1.2 { text += " · up to \(Fmt.usd(upper)) / day" }
        return text
    }

    @ViewBuilder private var badges: some View {
        if est.isThisMac, row.modelID == est.servingModelID { Chip(text: "Loaded here", tone: .info) }
        if isLeader { Chip(text: "Clearly ahead", tone: .positive) }
        else if isTied { Chip(text: "Tied for first", tone: .neutral) }
        if row.isBottleneck || row.economics?.status == "needs_machines" { Chip(text: "Demand > supply", tone: .caution) }
        if row.isThinSample { Chip(text: "few machines", tone: .caution) }
    }
    private var hasBadges: Bool {
        (est.isThisMac && row.modelID == est.servingModelID) || isLeader || isTied || row.isBottleneck || row.economics?.status == "needs_machines" || row.isThinSample
    }

}

// MARK: - Running vs serving, and who gets the money

private struct ServingCard: View {
    @ObservedObject var est: EstimatorStore
    let compact: Bool

    var body: some View {
        let chip = shortChip(est.chip)
        let eco = est.modelEconomics
        let row = est.row
        let entry = est.entry(for: est.modelID)
        let title = "Network activity · " + Fmt.model(est.modelID)
        let busy = row.flatMap { row in row.busyMachines.map { "\($0) of \(row.runningMachines)" } }
        let loaded = eco?.avgLoadedMachines.map { String(Int($0.rounded())) }
        let serving = eco?.avgBusyMachines.map { String(Int($0.rounded())) }
        let share = eco?.busyShare.map { " (\(Fmt.percent($0 * 100)))" } ?? ""
        let local = entry.map { $0.isLocal ? "Downloaded on this Mac" : "Not downloaded · " + Fmt.bytes($0.diskBytes) }
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Caption(title).lineLimit(1).help(title)
                if !compact {
                    KeyValueRow(key: "Serving now · " + chip, value: busy ?? Fmt.dash)
                    KeyValueRow(key: "Providers", value: Fmt.count(row?.networkProviders))
                    moneyRow("Output per million tokens", row?.outputUSDPerMillion)
                    moneyRow("Network revenue per day", row?.networkUSDPerDay)
                    KeyValueRow(key: "Model files", value: local ?? Fmt.dash, tone: entry?.isLocal == true ? .positive : nil)
                    Divider().opacity(0.4)
                }
                KeyValueRow(key: "Machines with model loaded", value: loaded ?? Fmt.dash)
                KeyValueRow(key: "Serving", value: (serving ?? Fmt.dash) + share)
                KeyValueRow(key: "Unserved requests", value: Fmt.percent(eco?.unmetShare.map { $0 * 100 }),
                            tone: (eco?.unmetShare ?? 0) > 0.1 ? .caution : nil)
                KeyValueRow(key: "Demand", value: eco?.statusTitle ?? Fmt.dash)
                Text(eco == nil ? "Network averages unavailable." : "Network averages over \(est.economics?.window ?? "7d").")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Divider().opacity(0.4)
                let summary = shareSummary(chip)
                Text(summary).font(.system(size: 12)).lineLimit(compact ? 3 : 2, reservesSpace: true)
                    .minimumScaleFactor(0.85).help(summary)
            }
        }
    }

    private func shareSummary(_ chip: String) -> String {
        guard let share = est.chipShare, let top = est.topChips else { return "Revenue share unavailable." }
        return "Last \(Int(est.peer?.chipWindowHours ?? 24)) h · \(chip) earned \(percent(share)) of model revenue. \(top.chips.map(shortChip).joined(separator: " and ")) earned \(percent(top.share))."
    }

    private func percent(_ share: Double) -> String {
        share < 0.01 ? "under 1%" : "\(Int((share * 100).rounded()))%"
    }
}

// MARK: - This Mac, tracked

private struct TrackedCard: View {
    @ObservedObject var est: EstimatorStore
    let compact: Bool
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Caption("Your Mac, tracked")
                if est.hasTrackedActivity {
                    if !compact {
                        VStack(spacing: 4) { ForEach(est.tracked.reversed()) { day in DayRow(day: day) } }
                    }
                    KeyValueRow(key: "Last 7 days", value: "\(String(format: "%.1f", est.trackedTotalOnlineHours)) h online · \(String(format: "%.1f", est.trackedTotalServingHours)) h serving")
                    moneyRow("Estimated revenue", est.trackedTotalUSD)
                    if let rate = est.trackedUsdPerOnlineHour, let projection = est.trackedProjection {
                        moneyRow("Per online hour", rate)
                        moneyRow("At your pace, \(Int(est.hoursPerDay)) h/day", projection.perMonth, suffix: " / month")
                    } else {
                        Text("Needs about an hour of online time before a per-hour rate means anything.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Text("Tracked while BloomBar is open. Public token rates exclude base rewards.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if est.trackedHasRepliesOnlyDays {
                        Text("Earlier days counted replies only (prompts weren't priced yet), so they read low. The per-hour rate uses only time tracked since.")
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("Nothing tracked yet.").font(.system(size: 13, weight: .medium))
                    Text("Run the provider with BloomBar open to track usage.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct DayRow: View {
    let day: DailyUsage
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Text(label).font(.system(size: 12)).frame(width: 36, alignment: .leading)
            Text(day.hasActivity ? "\(String(format: "%.1f", day.onlineHours)) h online · \(String(format: "%.1f", day.servingHours)) h serving" : "—")
                .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Text(day.hasActivity ? Fmt.usd(day.usd) : "").help(day.hasActivity ? Fmt.fullUSD(day.usd) : "").font(.system(size: 12, weight: .medium)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
    private static let dayParser: DateFormatter = {
        let parser = DateFormatter()
        parser.calendar = .autoupdatingCurrent
        parser.timeZone = .autoupdatingCurrent
        parser.dateFormat = "yyyy-MM-dd"
        return parser
    }()

    private var label: String {
        guard let date = Self.dayParser.date(from: day.day) else { return day.day }
        return date.formatted(.dateTime.weekday(.abbreviated))
    }
}

// MARK: - Chips compared, for the selected model

private struct LeagueCard: View {
    @ObservedObject var est: EstimatorStore
    let limit: Int

    var body: some View {
        let rows = est.league
        let top = Array(rows.prefix(limit))
        let rank = rows.firstIndex { $0.chip == est.chip }.map { $0 + 1 }
        let shown = top + (rank.map { r in (r > limit && r <= rows.count) ? [rows[r - 1]] : [] } ?? [])
        let peak = max(rows.map(\.medianUSDPerDay).max() ?? 0, 0.000_001)
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Caption("How chips compare · \(Fmt.model(est.modelID))").lineLimit(1)
                if shown.isEmpty {
                    Text("No chip data for this model.").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                ForEach(shown, id: \.chip) { cell in
                    let mine = cell.chip == est.chip
                    let thin = cell.isThinSample
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(shortChip(cell.chip)).font(.system(size: 12, weight: mine ? .semibold : .regular))
                            if mine { Chip(text: "Yours", tone: .info) }
                            if thin { Chip(text: "few machines", tone: .caution) }
                            Spacer()
                            Text("\(Fmt.usd(cell.medianUSDPerDay)) / day").help(Fmt.fullUSD(cell.medianUSDPerDay) + " / day").font(.system(size: 12)).monospacedDigit()
                        }
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 2).fill(mine ? Color.accentColor : Color.secondary.opacity(0.35))
                                .frame(width: max(2, geo.size.width * CGFloat(cell.medianUSDPerDay / peak)))
                        }.frame(height: 4)
                    }
                    .opacity(thin ? 0.65 : 1)
                    .accessibilityElement(children: .combine)
                }
                Text("Median daily usage revenue by chip. Small samples vary.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Over time, notes, freshness

private struct OverTimeCard: View {
    @ObservedObject var est: EstimatorStore
    var body: some View {
        let series = est.peerSeries
        let mine = est.tracked.map(\.usd)
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Caption("Over time")
                Group {
                    if series.count >= 2 {
                        VStack(spacing: 6) {
                            Text("\(Fmt.model(est.modelID)), per day, saved each day you open BloomBar").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            Sparkline(values: series.map(\.median), tone: .accentColor).frame(height: 44)
                            HStack {
                                Text(series.first?.day ?? "").font(.system(size: 10)).foregroundStyle(.tertiary)
                                Spacer()
                                Text("low \(Fmt.usd(series.map(\.median).min())) · high \(Fmt.usd(series.map(\.median).max()))")
                                    .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                                    .help("Low " + Fmt.fullUSD(series.map(\.median).min()) + " · High " + Fmt.fullUSD(series.map(\.median).max()))
                                Spacer()
                                Text(series.last?.day ?? "").font(.system(size: 10)).foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        Text("Open BloomBar on more days to see trends.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }.frame(height: 86)
                if mine.filter({ $0 > 0 }).count >= 2 {
                    Divider().opacity(0.4)
                    Text("Your estimated revenue, last 7 days").font(.system(size: 11)).foregroundStyle(.secondary)
                    Sparkline(values: mine, tone: .green).frame(height: 36)
                }
            }
        }
    }
}

private struct ReadingNotes: View {
    @ObservedObject var est: EstimatorStore
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Caption("How to read these numbers")
                bullet("The monthly projection adds request earnings to a historical base reward, scaled to the hours you choose.")
                bullet("For the current model, BloomBar uses this Mac’s rate after six priced hours online in the last 14 days. It counts input, cached and output tokens at public rates.")
                bullet("Until then, and for other models, BloomBar uses the median for your selected chip. After three saved days it averages up to seven daily medians.")
                bullet("The high estimate uses the average per loaded Mac when it exceeds the typical rate. Peer uptime is unknown.")
                bullet("The historical base assumes a loaded, connected Mac. Eligibility and funding can change. Check base_reward entries in Darkbloom’s earnings console for actual payments.")
                bullet("Amounts round to cents. Hover for full precision. Electricity and hardware costs are excluded.")
            }
        }
    }
    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("•").foregroundStyle(.secondary)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct FreshnessRow: View {
    @ObservedObject var est: EstimatorStore
    var body: some View {
        HStack {
            Text(est.peerAsOf.map { "Peer data as of \(Fmt.ago($0))" } ?? "Peer data loaded").font(.system(size: 11)).foregroundStyle(.tertiary)
            Spacer()
            Button { Task { await est.refresh() } } label: {
                Label("Refresh", systemImage: "arrow.clockwise").loading(est.isFetching)
            }
            .controlSize(.small).disabled(est.isFetching)
        }
    }
}

private struct NoPeerDataCard: View {
    @ObservedObject var est: EstimatorStore
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text("Peer earnings haven't loaded yet").font(.system(size: 13, weight: .semibold))
                Text("Refresh to load public network data.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let error = est.fetchError { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
                Button { Task { await est.refresh() } } label: {
                    Text("Load now").loading(est.isFetching)
                }.controlSize(.small).disabled(est.isFetching)
            }
        }
    }
}

/// A small inline caveat with an icon.
private struct Note: View {
    let icon: String
    var tone: Tone = .neutral
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon).foregroundStyle(tone.color).font(.system(size: 11)).padding(.top, 1)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
