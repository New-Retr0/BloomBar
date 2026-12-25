import XCTest
import Metal
@testable import DarkbloomControl

final class HolidayTests: XCTestCase {
    func testLocalCalendarBoundaries() throws {
        let formatter = ISO8601DateFormatter()
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let west = try XCTUnwrap(TimeZone(secondsFromGMT: -8 * 3600))
        for (date, expected) in [
            ("2026-09-30", nil), ("2026-10-01", HolidayEffect.halloween), ("2026-10-31", .halloween),
            ("2026-11-01", nil), ("2026-11-30", nil), ("2026-12-01", .snow), ("2026-12-31", .snow),
            ("2027-01-01", .newYear(day: 20270101)), ("2027-01-03", .newYear(day: 20270103)),
            ("2027-01-04", nil), ("2028-02-29", nil)
        ] {
            let midnight = try XCTUnwrap(formatter.date(from: date + "T00:00:00Z"))
            XCTAssertEqual(HolidayEffect.current(at: midnight, timeZone: utc), expected)
            XCTAssertEqual(HolidayEffect.current(at: midnight.addingTimeInterval(86399), timeZone: utc), expected)
            XCTAssertEqual(HolidayEffect.current(at: midnight, timeZone: west),
                           HolidayEffect.current(at: midnight.addingTimeInterval(-1), timeZone: utc))
        }
    }

    @MainActor func testOneBurstPerDayAcrossWindowsAndRelaunches() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        XCTAssertTrue(prefs.claimNewYearBurst(day: 20270101))
        XCTAssertFalse(prefs.claimNewYearBurst(day: 20270101))
        let relaunched = Preferences(defaults: defaults)
        XCTAssertFalse(relaunched.claimNewYearBurst(day: 20270101))
        XCTAssertTrue(relaunched.claimNewYearBurst(day: 20270102))
    }

    func testHiddenSidebarKeepsOnlyTheWebInTheWindow() {
        XCTAssertEqual(HolidayEffect.halloween.instances(width: 900, height: 700, showSidebarArt: false), 1)
        XCTAssertEqual(HolidayEffect.halloween.instances(width: 360, height: 490), 2)
    }

    func testMetalEffectsRenderOnBothSurfaces() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        for effect in [HolidayEffect.halloween, .snow, .newYear(day: 20270101)] {
            let pipeline = try XCTUnwrap(HolidayPipeline.pipeline(for: effect))
            for width in [360, 940] {
                let height = 480
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                    width: width, height: height, mipmapped: false)
                descriptor.storageMode = .shared
                descriptor.usage = .renderTarget
                let texture = try XCTUnwrap(pipeline.device.makeTexture(descriptor: descriptor))
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = texture
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
                pass.colorAttachments[0].storeAction = .store
                let buffer = try XCTUnwrap(pipeline.queue.makeCommandBuffer())
                let encoder = try XCTUnwrap(buffer.makeRenderCommandEncoder(descriptor: pass))
                if effect == .snow { XCTAssertNotNil(pipeline.winterState) }
                pipeline.encode(encoder, effect: effect, size: CGSize(width: width, height: height),
                                elapsed: effect == .halloween ? 1.6 : 0.45, dark: true, sidebarWidth: width > 500 ? 192 : 0)
                encoder.endEncoding()
                buffer.commit()
                buffer.waitUntilCompleted()
                XCTAssertNil(buffer.error)
                var pixels = [UInt32](repeating: 0, count: width * height)
                texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                XCTAssertTrue(pixels.contains { $0 != 0 })
                if effect == .snow && width > 500 {
                    let scenePixels = (350..<412).reduce(0) { total, row in
                        total + pixels[(row * width)..<(row * width + 165)].filter { $0 >> 24 > 150 }.count
                    }
                    XCTAssertGreaterThan(scenePixels, 100, "Missing winter illustration")
                    // The snowbank meets the divider without spilling into the content pane.
                    let edge = (403..<411).map { pixels[$0 * width + 191] >> 24 }
                    XCTAssertTrue(edge.contains { $0 > 150 })
                    XCTAssertFalse((403..<411).contains { pixels[$0 * width + 193] >> 24 > 150 })
                }
                if effect == .halloween {
                    XCTAssertTrue(pixels.prefix(width * 110).contains { $0 != 0 })
                    if width == 360 {
                        XCTAssertTrue(pixels.suffix(width * 60).contains { $0 != 0 })
                    } else {
                        let ghost = pixels[(width * 348)..<(width * 377)].contains { $0 != 0 }
                        XCTAssertTrue(ghost)
                        XCTAssertFalse(pixels.suffix(width * 66).contains { $0 != 0 })
                        for row in 110..<height {
                            XCTAssertFalse(pixels[(row * width + 170)..<((row + 1) * width)].contains { $0 != 0 })
                        }
                    }
                }
            }
        }
    }
}
