import SwiftUI
import DarkbloomKit

struct EarningsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.compactLayout) private var compact
    private var earnings: EarningsStore { model.earnings }

    var body: some View {
        DetailPage(model: model, title: "Earnings", subtitle: "Account balance and estimated usage revenue.") {
            WalletView(wallet: model.wallet, demo: model.isDemo)
            if compact { compactBody } else { fullBody }
        }
    }

    /// The base reward is paid on top and isn't in any figure on this page. This is what it could be worth for the time this Mac was
    /// loaded and connected today ("up to": the shared pool can ration it).
    @ViewBuilder private var baseRewardLine: some View {
        let hours = earnings.usage.recent(1).last?.onlineHours ?? 0
        let upTo = BaseReward.perDayUSD(memoryGB: earnings.machine.memoryGB, hoursPerDay: hours)
        if hours >= 0.25, upTo > 0 {
            Text("Base excluded. Up to \(Fmt.usd(upTo)) for \(String(format: "%.1f", hours)) h today.")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                .help("Historical base reward up to " + Fmt.fullUSD(upTo))
        } else if BaseReward.monthlyUSD(memoryGB: earnings.machine.memoryGB) > 0 {
            Text("Usage estimates exclude any base reward.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // Inline: the three windows, the chart, and only *your* model's rate (the feed has ~17 models).
    @ViewBuilder private var compactBody: some View {
        let day = earnings.day
        let hour = earnings.hour
        HStack(spacing: Theme.Space.s) {
            WindowCard(title: "1 min", window: earnings.minute, compact: true)
            WindowCard(title: "1 hour", window: hour, compact: true)
            WindowCard(title: "24 hours", window: day, compact: true)
        }
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack { Caption(day.usd == nil ? "Hourly tokens" : "Hourly estimate"); Spacer(); rateSummary(hour) }
                BarChart(buckets: earnings.buckets, priced: day.usd != nil).equatable().frame(height: 70)
            }
        }
        yourRate
        baseRewardLine
        Text("Local token counts at public rates. Actual payouts vary.")
            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Button("All rates and network ↗") { model.openWindow?(.earnings) }.buttonStyle(.link).font(.system(size: 12))
    }

    @ViewBuilder private var yourRate: some View {
        let id = model.snapshot.primaryModelID
        Card {
            VStack(spacing: 6) {
                KeyValueRow(key: "Your model", value: Fmt.model(id))
                if let price = earnings.pricing?.price(for: id) {
                    KeyValueRow(key: "Output rate", value: price.outputUSDPerMillion.map { Fmt.usd($0) + " / M tokens" } ?? Fmt.dash)
                        .help(Fmt.fullUSD(price.outputUSDPerMillion) + " / M tokens")
                    KeyValueRow(key: "Providers", value: price.providers.map(String.init) ?? Fmt.dash)
                } else {
                    KeyValueRow(key: "Output rate", value: earnings.isFetching ? "Loading…" : "Not loaded")
                    KeyValueRow(key: "Providers", value: Fmt.dash)
                }
            }
        }
    }

    @ViewBuilder private var fullBody: some View {
        let day = earnings.day
        let hour = earnings.hour
        Group {
            HStack(spacing: Theme.Space.m) {
                WindowCard(title: "Last minute", window: earnings.minute)
                WindowCard(title: "Last hour", window: hour)
                WindowCard(title: "Last 24 hours", window: day)
            }
            Card {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    HStack {
                        Caption(day.usd == nil ? "Hourly tokens" : "Hourly estimate")
                        Spacer()
                        rateSummary(hour)
                    }
                    BarChart(buckets: earnings.buckets, priced: day.usd != nil).equatable().frame(height: 90)
                }
            }
            baseRewardLine
            Text("Local token counts at public rates. Actual payouts vary.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            HStack {
                SectionTitle("Public rates")
                Spacer()
                if let error = earnings.networkError {
                    Label("Refresh failed", systemImage: "wifi.exclamationmark")
                        .font(.caption).foregroundStyle(.orange).help(error)
                } else if let age = earnings.pricingAge {
                    Text("Updated \(Fmt.ago(Date().addingTimeInterval(-age)))").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Button { Task { await earnings.refreshPricing(force: true) } } label: {
                    Label("Refresh", systemImage: "arrow.clockwise").loading(earnings.isFetching)
                }.controlSize(.small).disabled(earnings.isFetching)
            }
            PricingTable(pricing: earnings.pricing, configured: Set(model.snapshot.configuredModels))

            if let net = earnings.network?.network {
                SectionTitle("Network right now")
                Text("Network-wide activity.").font(.system(size: 11)).foregroundStyle(.secondary)
                Card {
                    VStack(spacing: 6) {
                        KeyValueRow(key: "Active providers", value: Fmt.count(net.activeProviders))
                        KeyValueRow(key: "Active requests", value: Fmt.count(net.activeRequests))
                        KeyValueRow(key: "Queued requests", value: Fmt.count(net.queuedRequests), tone: (net.queuedRequests ?? 0) > 0 ? .caution : nil)
                        KeyValueRow(key: "Utilization", value: Fmt.percent(net.utilizationPercent))
                        KeyValueRow(key: "Capacity", value: net.capacityTps.map { String(format: "%.0f tok/s", $0) } ?? Fmt.dash)
                        KeyValueRow(key: "Bottleneck model", value: net.bottleneckModel.map(Fmt.model) ?? "None")
                    }
                }
            }
        }
    }

    private func rateSummary(_ hour: EarningsWindow) -> some View {
        let fallback = hour.tokensPerSecond.map { Fmt.rate($0) } ?? "No rate yet"
        return Text(hour.usdPerHour.map { Fmt.usd($0) + "/hr measured" } ?? fallback)
            .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            .help(hour.usdPerHour.map { Fmt.fullUSD($0) + "/hr measured" } ?? fallback)
    }
}

private struct WindowCard: View {
    let title: String
    let window: EarningsWindow
    var compact = false
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                Caption(title)
                Text(window.usd != nil ? Fmt.usd(window.usd) : Fmt.tokens(window.tokens))
                    .font(.system(size: compact ? 15 : 20, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(height: compact ? 18 : 24, alignment: .leading)
                    .help(window.usd.map { Fmt.fullUSD($0) } ?? "\(window.tokens) tokens")
                // Three cards share 308pt inline, so the detail line moves to the window.
                if !compact {
                    Text(window.promptTokens > 0
                         ? "\(Fmt.tokens(window.tokens)) out · \(Fmt.tokens(window.promptTokens)) in · \(Fmt.count(window.requests)) requests"
                         : "\(Fmt.tokens(window.tokens)) tokens · \(Fmt.count(window.requests)) requests")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                } else {
                    Text("\(Fmt.tokens(window.tokens)) tok").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct PricingTable: View {
    let pricing: PublicPricing?
    let configured: Set<String>
    private func sorted(_ prices: [PublicPrice]) -> [PublicPrice] {
        prices.sorted { a, b in
            let ay = configured.contains(a.modelID), by = configured.contains(b.modelID)
            if ay != by { return ay }
            return Fmt.model(a.modelID).localizedStandardCompare(Fmt.model(b.modelID)) == .orderedAscending
        }
    }

    var body: some View {
        Card {
            if let pricing, !pricing.prices.isEmpty {
                VStack(spacing: 6) {
                    HStack {
                        Text("Model").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Input").frame(width: 70, alignment: .trailing)
                        Text("Output").frame(width: 70, alignment: .trailing)
                        Text("Providers").frame(width: 70, alignment: .trailing)
                    }.font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    ForEach(sorted(pricing.prices), id: \.modelID) { price in
                        HStack {
                            HStack(spacing: 4) {
                                Text(Fmt.model(price.modelID)).lineLimit(1)
                                if configured.contains(price.modelID) { Chip(text: "Yours", tone: .info) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            rate(price.inputUSDPerMillion)
                            rate(price.outputUSDPerMillion)
                            Text(price.providers.map(String.init) ?? Fmt.dash).frame(width: 70, alignment: .trailing)
                        }.font(.system(size: 12)).monospacedDigit().frame(height: 18)
                        .opacity((price.providers ?? 1) == 0 ? 0.5 : 1)      // nobody serves it right now
                    }
                    Text("USD per million tokens. Dimmed models have no active providers.")
                        .font(.system(size: 10)).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("Public rates unavailable.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }
    private func rate(_ value: Double?) -> some View {
        Text(Fmt.usd(value)).lineLimit(1).minimumScaleFactor(0.8)
            .frame(width: 70, alignment: .trailing)
            .help(value.map { Fmt.fullUSD($0) + " / M tokens" } ?? "Rate unavailable")
    }
}

struct BarChart: View, Equatable {
    let buckets: [EarningsBucket]
    let priced: Bool

    private func tooltip(_ bucket: EarningsBucket) -> String {
        let hour = bucket.start.formatted(date: .omitted, time: .shortened)
        let amount = priced ? " · " + Fmt.fullUSD(bucket.usd) : ""
        return "\(hour) · \(bucket.tokens) tokens" + amount
    }

    var body: some View {
        let values = buckets.map { priced ? ($0.usd ?? 0) : Double($0.tokens) }
        let peak = max(values.max() ?? 0, 0.000_001)
        VStack(spacing: 4) {
            GeometryReader { geo in
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.accentColor.gradient).opacity(index == values.count - 1 ? 1 : 0.6)
                            .frame(height: max(2, geo.size.height * CGFloat(value / peak)))
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .contentShape(Rectangle())
                            .help(tooltip(buckets[index]))
                    }
                }.frame(maxHeight: .infinity, alignment: .bottom)
            }
            HStack {
                Text("24h ago"); Spacer(); Text("12h"); Spacer(); Text("now")
            }.font(.system(size: 9)).foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hourly estimate over the last 24 hours")
    }
}
