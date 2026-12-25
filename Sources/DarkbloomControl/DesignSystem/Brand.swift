import AppKit
import SwiftUI
import DarkbloomKit

/// The app's mark and its menu-bar rendering.
///
/// The vendor's logo is a *resource*, not code: if `DarkbloomMark.svg` is in the
/// app bundle it is used, otherwise a neutral drawn bloom is. A public build can
/// therefore ship without the vendor mark (Darkbloom's licence grants no logo
/// rights) and a personal build can bundle it, with no code change.
enum Brand {
    static let vendorMark: NSImage? = {
        guard let url = Bundle.main.url(forResource: "DarkbloomMark", withExtension: "svg"),
              let data = try? Data(contentsOf: url) else { return nil }
        return NSImage(data: data)
    }()

    /// The choices for the menu-bar glyph. Only `.darkbloom` depends on the optional vendor SVG.
    enum MarkStyle: String, CaseIterable, Identifiable {
        case bloom, darkbloom, bolt
        var id: String { rawValue }
        var title: String {
            switch self { case .bloom: "Bloom"; case .darkbloom: "Darkbloom"; case .bolt: "Bolt" }
        }
        var isAvailable: Bool { self != .darkbloom || Brand.vendorMark != nil }
    }

    /// Draws the mark in `style`, filled with `color`, into `rect`.
    static func drawMark(in rect: NSRect, color: NSColor, style: MarkStyle = .bloom) {
        switch style {
        case .darkbloom:
            if let svg = vendorMark { drawTinted(svg, in: rect, color: color) } else { drawBloom(in: rect, color: color) }
        case .bloom: drawBloom(in: rect, color: color)
        case .bolt:
            if let symbol = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: rect.height, weight: .bold)) {
                drawTinted(symbol, in: rect, color: color)
            } else { drawBloom(in: rect, color: color) }
        }
    }

    /// Recolours `image` at FULL alpha (a partial-alpha sourceAtop fill would let the image's own colour show
    /// through), then composites the result with the requested opacity. Keeps the image's aspect ratio.
    private static func drawTinted(_ image: NSImage, in rect: NSRect, color: NSColor) {
        let aspect = image.size.width / max(image.size.height, 1)
        var target = rect
        if aspect < rect.width / rect.height {
            target.size.width = rect.height * aspect
            target.origin.x += (rect.width - target.width) / 2
        } else if aspect > rect.width / rect.height {
            target.size.height = rect.width / aspect
            target.origin.y += (rect.height - target.height) / 2
        }
        let opaque = color.withAlphaComponent(1)
        let tinted = NSImage(size: target.size, flipped: false) { r in
            image.draw(in: r)
            opaque.setFill()
            r.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: target, from: .zero, operation: .sourceOver, fraction: color.alphaComponent)
    }

    /// Three petals around a centre.
    private static func drawBloom(in rect: NSRect, color: NSColor) {
        color.setFill()
        let c = NSPoint(x: rect.midX, y: rect.midY - rect.height * 0.04)
        for angle in [0.0, 120.0, 240.0] {
            let petal = NSBezierPath(ovalIn: NSRect(x: -rect.width * 0.17, y: rect.height * 0.04,
                                                    width: rect.width * 0.34, height: rect.height * 0.46))
            var t = AffineTransform(translationByX: c.x, byY: c.y)
            t.rotate(byDegrees: CGFloat(angle))
            petal.transform(using: t)
            petal.fill()
        }
    }

    /// What the menu-bar badge should be for a health state.
    enum Badge: Equatable { case none, dot(NSColor), ring }

    static func glyph(for health: ProviderHealth) -> (dimmed: Bool, badge: Badge) {
        switch health.kind {
        case .stopped: return (true, .none)
        case .offHours: return (true, .dot(.systemIndigo))          // waiting for its next window, on purpose
        case .setupRequired: return (true, .dot(.systemOrange))
        case .unreachable, .error: return (false, .dot(.systemRed))
        case .attention, .degraded: return (false, .dot(.systemOrange))
        case .starting, .working: return (false, .ring)
        case .ready: return (false, .none)
        case .serving: return (false, .dot(.systemGreen))
        }
    }

    /// A static, appearance-aware status image. It is drawn lazily, so the label
    /// colour tracks light/dark/tinted menu bars. Never animated.
    static func statusImage(for health: ProviderHealth, style: MarkStyle = .bloom, size: CGFloat = 18) -> NSImage {
        let (dimmed, badge) = glyph(for: health)
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let markRect = rect.insetBy(dx: 1.5, dy: 1)
            Brand.drawMark(in: markRect, color: NSColor.labelColor.withAlphaComponent(dimmed ? 0.45 : 1), style: style)
            let d: CGFloat = 7
            let badgeRect = NSRect(x: rect.maxX - d - 0.5, y: rect.minY + 0.5, width: d, height: d)
            switch badge {
            case .none: break
            case .dot(let color):
                NSGraphicsContext.current?.compositingOperation = .clear      // knock-out halo for contrast
                NSBezierPath(ovalIn: badgeRect.insetBy(dx: -1.4, dy: -1.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                color.setFill()
                NSBezierPath(ovalIn: badgeRect).fill()
            case .ring:
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: badgeRect.insetBy(dx: -1.4, dy: -1.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                let ring = NSBezierPath(ovalIn: badgeRect.insetBy(dx: 1, dy: 1))
                ring.lineWidth = 1.5
                NSColor.labelColor.setStroke()
                ring.stroke()
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = health.accessibilitySummary
        return image
    }
}

/// The mark as a SwiftUI view, tinted with the current foreground style.
struct MarkView: View {
    var size: CGFloat = 22
    var style: Brand.MarkStyle = .bloom
    var body: some View {
        Image(nsImage: NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            Brand.drawMark(in: rect, color: NSColor.labelColor, style: style)
            return true
        })
        .accessibilityHidden(true)
    }
}
