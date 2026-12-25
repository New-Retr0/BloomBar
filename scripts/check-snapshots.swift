import Foundation
import ImageIO
import CoreGraphics

// Regression baselines are in points. Compare layout and contrast, not exact
// raster bytes, so the same tests work at 1x and 2x and with font smoothing.
func require(_ condition: Bool, _ detail: String) {
    guard condition else {
        FileHandle.standardError.write(Data("Snapshot regression: \(detail)\n".utf8))
        exit(1)
    }
}

require(CommandLine.arguments.count == 2, "Pass the directory created by BloomBar --snapshot")
let input = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
var baselines: [String: (Int, Int)] = [:]
func register(_ scenes: String, width: Int, height: Int, prefix: String) {
    for name in scenes.split(separator: " ") { baselines[prefix + name] = (width, height) }
}
register("agents-missing capacity-short confirm-stop download error estimator-empty link-account partial ready serving setup-flow setup setup-ready stale starting stopped trust twoModels unreachable update vendor-missing", width: 360, height: 384, prefix: "popover-")
register("earnings estimator-empty estimator models overview-memory-short overview-setup overview trust", width: 360, height: 384, prefix: "inline-")
register("earnings models overview schedule settings trust", width: 940, height: 720, prefix: "details-")
register("estimator", width: 940, height: 2500, prefix: "details-")
register("maintenance", width: 940, height: 1200, prefix: "details-")
register("setup-ready setup-flow", width: 820, height: 700, prefix: "details-")
register("overview-starting", width: 820, height: 620, prefix: "details-")
register("overview-memory-short", width: 820, height: 760, prefix: "details-")
register("maintenance-notdownloaded", width: 820, height: 1100, prefix: "details-")
register("estimator-ultra512", width: 820, height: 1250, prefix: "details-")
register("estimator-empty maintenance-memory-short", width: 820, height: 1300, prefix: "details-")
register("maintenance-tuning maintenance-tunefailed", width: 820, height: 1500, prefix: "details-")
register("statusitem", width: 168, height: 28, prefix: "")
register("icon-styles", width: 112, height: 84, prefix: "")

func check(_ scene: String, dark: Bool, width: Int, height: Int) {
    let name = scene + (dark ? "-dark.png" : "-light.png")
    let file = input.appendingPathComponent(name)
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        require(false, "\(name) missing or unreadable")
        return
    }
    require([1, 2].contains { image.width == width * $0 && image.height == height * $0 },
            "\(name) expected \(width)×\(height) pt, got \(image.width)×\(image.height) px")
    var pixels = [UInt8](repeating: 0, count: width * height)
    pixels.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    // A blank detail view with only its sidebar rendered must fail too.
    let left = scene.hasPrefix("details-") ? 220 : 0
    var foreground = 0, background = 0
    for y in 0..<min(600, height) {
        for x in left..<width {
            let value = pixels[y * width + x]
            if dark ? value > 140 : value < 140 { foreground += 1 }
            if dark ? value < 110 : value > 175 { background += 1 }
        }
    }
    let area = (width - left) * min(600, height)
    require(background > area / 2 && foreground > area / 600, "\(name) blank, low contrast or incorrect appearance")
    if ["popover-ready", "popover-serving", "popover-stopped"].contains(scene) {
        // Baselines for the wordmark, status, request label and estimate. Track
        // the vertical center of the text rather than exact glyph shapes.
        for (label, xs, target) in [("wordmark", 42..<125, 29), ("status", 43..<167, 75),
                                    ("requests", 18..<86, 165), ("estimate", 26..<95, 259)] {
            var total = 0, weighted = 0
            for y in (target - 16)...(target + 16) {
                for x in xs {
                    let value = pixels[y * width + x]
                    if dark ? value > 120 : value < 157 { total += 1; weighted += y }
                }
            }
            require(total > 25 && abs(weighted / total - target) <= 6, "\(name) missing or displaced \(label)")
        }
    }
}

for scene in baselines.keys.sorted() {
    let (width, height) = baselines[scene]!
    for dark in [false, true] {
        autoreleasepool { check(scene, dark: dark, width: width, height: height) }
    }
}
print("PASS \(baselines.count * 2) light and dark snapshots, menu alignment, dimensions and contrast")
