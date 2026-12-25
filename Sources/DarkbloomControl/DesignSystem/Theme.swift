import SwiftUI
import DarkbloomKit

/// Semantic styling. Everything resolves through system colours, so light mode,
/// dark mode, increased contrast and accent changes work with no special cases.
enum Theme {
    enum Space {
        static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24
    }
    static let cardRadius: CGFloat = 15
    static let popoverWidth: CGFloat = 360
    static let popoverHeight: CGFloat = 384

    static func color(_ tone: Tone) -> Color {
        switch tone {
        case .neutral: return .secondary
        case .positive: return .green
        case .info: return .accentColor
        case .caution: return .orange
        case .critical: return .red
        }
    }
}

extension Tone {
    var color: Color { Theme.color(self) }
}

/// True when a page is rendered inline in the 360pt popover instead of the control window.
/// Pages share one body and adapt to it, so the two never drift apart.
private struct CompactLayoutKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var compactLayout: Bool {
        get { self[CompactLayoutKey.self] }
        set { self[CompactLayoutKey.self] = newValue }
    }
}

/// A quiet grouped surface that reads on both vibrant popover and plain window backgrounds.
struct Card<Content: View>: View {
    var tint: Color? = nil
    @ViewBuilder var content: Content

    @Environment(\.compactLayout) private var compact
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        content
            .padding(compact ? 12 : 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if opaque { shape.fill(Color(nsColor: .controlBackgroundColor)) }
                else {
                    shape.fill(.thinMaterial)
                    shape.fill(LinearGradient(colors: [Color(nsColor: .highlightColor).opacity(scheme == .dark ? 0.055 : 0.37), .clear],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                if let tint { shape.fill(tint.opacity(0.085)) }
            }
            .overlay(shape.strokeBorder((tint ?? Color.primary).opacity(contrast == .increased ? 0.5 : (tint == nil ? 0.105 : 0.3)), lineWidth: 0.75))
    }
}

/// Keep the capsule readable over plain backgrounds and in high contrast.
/// Offscreen AppKit captures omit compositor materials, just like the popover backdrop.
private struct BloomButton: ViewModifier {
    let primary: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    private static let offscreen = CommandLine.arguments.contains("--snapshot")

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !opaque, !Self.offscreen {
            Group {
                if primary { content.buttonStyle(.glassProminent) }
                else { content.buttonStyle(.glass) }
            }
            .buttonBorderShape(.capsule)
            .overlay {
                Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.46 : 0.15), lineWidth: 0.8)
                    .allowsHitTesting(false)
            }
        } else {
            content.buttonStyle(SolidCapsule(primary: primary))
        }
    }
}

private struct SolidCapsule: ButtonStyle {
    let primary: Bool
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let height: CGFloat = size == .large ? 30 : (size == .small ? 20 : 24)
        configuration.label
            .font(.system(size: size == .large ? 13 : 12, weight: .medium))
            .padding(.horizontal, 12).frame(height: height)
            .foregroundStyle(primary && enabled ? Color(nsColor: .alternateSelectedControlTextColor) : Color.primary)
            .background {
                if primary && enabled { Capsule().fill(.tint) }
                else { Capsule().fill(Color(nsColor: .controlBackgroundColor)) }
            }
            .overlay(Capsule(style: .circular).strokeBorder(.primary.opacity(contrast == .increased ? 0.55 : 0.22), lineWidth: 1))
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.55)
    }
}

extension View {
    func bloomButton(primary: Bool = false) -> some View {
        modifier(BloomButton(primary: primary))
    }

    @ViewBuilder func glassGroup() -> some View {
        if #available(macOS 26.0, *), !CommandLine.arguments.contains("--snapshot") { GlassEffectContainer(spacing: 6) { self } }
        else { self }
    }

}

struct Wordmark: View {
    var body: some View {
        HStack(spacing: 7) {
            MarkView(size: 18, style: .bloom)
            Text("BloomBar").font(.system(size: 15, weight: .semibold))
        }
    }
}

struct StatusDot: View {
    var tone: Tone
    var size: CGFloat = 9
    var body: some View {
        Circle().fill(tone.color).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Small caption used above values.
struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
    }
}

struct StatTile: View {
    let label: String
    let value: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Caption(label)
            Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.8)
            if let detail { Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct KeyValueRow: View {
    let key: String
    let value: String
    var tone: Tone? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).foregroundStyle(.secondary)
            Spacer(minLength: Theme.Space.m)
            Text(value).foregroundStyle(tone?.color ?? Color.primary).multilineTextAlignment(.trailing)
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .combine)
    }
}

/// An inline notice: icon, message, optional action. Used for the few things
/// that genuinely need the owner (attention, queued restart, update available).
struct Banner: View {
    var tone: Tone
    var icon: String
    var title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        Card(tint: tone.color) {
            HStack(alignment: .top, spacing: Theme.Space.s) {
                Image(systemName: icon).foregroundStyle(tone.color).font(.system(size: 14, weight: .semibold))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    if let message, !message.isEmpty {
                        Text(message).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let actionTitle, let action {
                        Button(actionTitle, action: action).controlSize(.small).padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The Braille loading glyph from the original design: text-only, and it
/// animates only while on screen and only when Reduce Motion is off.
struct BrailleSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var size: CGFloat = 15
    /// Blue by default: it means "working on it", as opposed to the orange triangle for "needs a look".
    var tint: Color = .blue
    private static let frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

    var body: some View {
        Group {
            if reduceMotion {
                glyph("⠿")
            } else {
                TimelineView(.periodic(from: .now, by: 0.12)) { context in
                    let index = Int(context.date.timeIntervalSinceReferenceDate / 0.12) % Self.frames.count
                    glyph(Self.frames[index])
                }
            }
        }
        .foregroundStyle(tint)
        .accessibilityLabel("Working")
    }

    private func glyph(_ text: String) -> some View {
        Text(text).font(.system(size: size, weight: .semibold, design: .monospaced)).frame(width: size + 3, height: size + 3)
    }
}

extension View {
    /// Always lay out the full label. The spinner paints inside its bounds.
    func loading(_ busy: Bool) -> some View {
        opacity(busy ? 0 : 1)
            .overlay { if busy { BrailleSpinner(size: 12) } }
    }
}
/// A compact area sparkline. Draws nothing misleading for empty data.
struct Sparkline: View {
    let values: [Double]
    var tone: Color = .accentColor

    var body: some View {
        GeometryReader { geo in
            let maxValue = max(values.max() ?? 0, 0.000_001)
            let points: [CGPoint] = values.enumerated().map { index, value in
                let x = values.count > 1 ? geo.size.width * CGFloat(index) / CGFloat(values.count - 1) : 0
                let y = geo.size.height - (geo.size.height - 3) * CGFloat(value / maxValue) - 1.5
                return CGPoint(x: x, y: y)
            }
            ZStack {
                if points.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: points[0].x, y: geo.size.height))
                        points.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: points.last!.x, y: geo.size.height))
                        p.closeSubpath()
                    }.fill(LinearGradient(colors: [tone.opacity(0.28), tone.opacity(0)], startPoint: .top, endPoint: .bottom))
                    Path { p in p.move(to: points[0]); points.dropFirst().forEach { p.addLine(to: $0) } }
                        .stroke(tone, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    if let last = points.last { Circle().fill(tone).frame(width: 5, height: 5).position(last) }
                }
            }
        }
        .accessibilityHidden(true)
    }
}
