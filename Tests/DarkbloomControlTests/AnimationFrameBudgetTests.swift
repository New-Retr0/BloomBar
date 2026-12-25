import XCTest
import DarkbloomKit
@testable import DarkbloomControl

final class AnimationFrameBudgetTests: XCTestCase {
    func testSaturatedSurfaceSkipsFramesUntilCompletionWithoutBlockingOtherSurfaces() {
        let ring = AnimationFrameBudget()
        let snow = AnimationFrameBudget()
        XCTAssertTrue(snow.acquire())
        XCTAssertTrue(snow.acquire())
        XCTAssertFalse(snow.acquire())
        XCTAssertTrue(ring.acquire())
        ring.release()
        snow.release()
        XCTAssertTrue(snow.acquire())
        XCTAssertFalse(snow.acquire())
        snow.release()
        snow.release()
    }

    func testServingReservesHeadroomOnlyForDecorativeSurfaces() {
        XCTAssertEqual(FramePolicy.rate(screenHz: 120, decorative: false, serving: true), 120)
        XCTAssertEqual(FramePolicy.rate(screenHz: 120, decorative: true, serving: true), 60)
        XCTAssertEqual(FramePolicy.rate(screenHz: 120, decorative: true, serving: false), 120)
        XCTAssertEqual(FramePolicy.rate(screenHz: 48, decorative: true, serving: true), 48)
        XCTAssertEqual(FramePolicy.rate(screenHz: 0, decorative: false, serving: true), 60)
        XCTAssertEqual(FramePolicy.rate(screenHz: 240, decorative: false, serving: false), 120)
        var snapshot = FixtureProviderService.snapshot(for: .serving)
        XCTAssertTrue(FramePolicy.serving(snapshot))
        snapshot.state.fresh = false
        XCTAssertFalse(FramePolicy.serving(snapshot))
        snapshot.state.fresh = true
        snapshot.state.pidMatches = false
        XCTAssertFalse(FramePolicy.serving(snapshot))
        XCTAssertFalse(FramePolicy.serving(FixtureProviderService.snapshot(for: .ready)))
    }

    func testPresentationRateUsesTimestampsAndSeparatesDrops() {
        var stats = FramePacing()
        stats.record(10)
        stats.record(10 + 1.0 / 120)
        stats.record(0)
        stats.record(10 + 3.0 / 120)
        stats.record(10 + 2.0 / 120) // late callback
        XCTAssertEqual(stats.intervals, 2)
        XCTAssertEqual(stats.dropped, 1)
        XCTAssertEqual(stats.fps, 80, accuracy: 0.001)
        XCTAssertEqual(stats.longest, 1.0 / 60, accuracy: 0.0001)
    }
}
