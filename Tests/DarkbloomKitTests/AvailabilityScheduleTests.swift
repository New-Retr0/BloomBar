import XCTest
@testable import DarkbloomKit

/// The provider enforces the schedule; these pin the app's reading of it (what's open now, when it changes, how many hours a day)
/// against the vendor's rules: days name the day a window starts, and a window ending at or before its start runs past midnight.
final class AvailabilityScheduleTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()

    /// 2026-11-23 is a Monday.
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }
    private func schedule(_ windows: ScheduleWindow...) -> AvailabilitySchedule { AvailabilitySchedule(enabled: true, windows: windows) }

    func testNightlyWindowOpensAtTenAndClosesAtSevenTheNextMorning() {
        let s = schedule(AvailabilitySchedule.nightly())
        XCTAssertFalse(s.isOpen(at: at(25, 12), calendar: calendar))             // Wed noon
        XCTAssertTrue(s.isOpen(at: at(25, 22), calendar: calendar))
        XCTAssertTrue(s.isOpen(at: at(26, 6, 59), calendar: calendar))           // Thu 06:59, the same window
        XCTAssertFalse(s.isOpen(at: at(26, 7), calendar: calendar))
    }

    func testAWindowStartedOnFridayRunsIntoSaturdayButNotSunday() {
        let s = schedule(ScheduleWindow(days: [.fri], startMinutes: 22 * 60, endMinutes: 7 * 60))
        XCTAssertTrue(s.isOpen(at: at(28, 3), calendar: calendar))               // Sat 03:00
        XCTAssertFalse(s.isOpen(at: at(29, 3), calendar: calendar))              // Sun 03:00: no window started Saturday
        XCTAssertFalse(s.isOpen(at: at(27, 12), calendar: calendar))             // Fri noon, before it opens
    }

    func testASundayNightWindowWrapsIntoMonday() {
        let s = schedule(ScheduleWindow(days: [.sun], startMinutes: 22 * 60, endMinutes: 7 * 60))
        XCTAssertTrue(s.isOpen(at: at(30, 3), calendar: calendar))               // Mon 30 Nov 03:00
        XCTAssertFalse(s.isOpen(at: at(30, 8), calendar: calendar))
    }

    func testNextTransitionIsTheNextOpeningWhenClosedAndTheNextClosingWhenOpen() throws {
        let s = schedule(AvailabilitySchedule.nightly())
        let opening = try XCTUnwrap(s.nextTransition(after: at(25, 12), calendar: calendar))
        XCTAssertTrue(opening.opens)
        XCTAssertEqual(opening.at, at(25, 22))
        let closing = try XCTUnwrap(s.nextTransition(after: at(25, 23), calendar: calendar))
        XCTAssertFalse(closing.opens)
        XCTAssertEqual(closing.at, at(26, 7))
    }

    func testBackToBackWindowsAreOneStretchWithNoClosingBetweenThem() throws {
        // Sat and Sun all day are two 24 h windows: the provider must not drop out at midnight between them.
        let s = schedule(AvailabilitySchedule.weekends())
        XCTAssertTrue(s.isOpen(at: at(29, 0, 0), calendar: calendar))
        let closing = try XCTUnwrap(s.nextTransition(after: at(28, 12), calendar: calendar))
        XCTAssertFalse(closing.opens)
        XCTAssertEqual(closing.at, at(30, 0))                                    // Monday 00:00, not Sunday 00:00
    }

    func testHoursAreCountedOncePerMinuteEvenWhenWindowsOverlap() {
        XCTAssertEqual(schedule(AvailabilitySchedule.nightly()).hoursPerDay, 9, accuracy: 1e-9)
        XCTAssertEqual(schedule(AvailabilitySchedule.weekdayNights()).hoursPerWeek, 45, accuracy: 1e-9)
        XCTAssertEqual(schedule(AvailabilitySchedule.weekends()).hoursPerWeek, 48, accuracy: 1e-9)
        let overlapping = schedule(ScheduleWindow(days: [.mon], startMinutes: 9 * 60, endMinutes: 17 * 60),
                                   ScheduleWindow(days: [.mon], startMinutes: 12 * 60, endMinutes: 20 * 60))
        XCTAssertEqual(overlapping.hoursPerWeek, 11, accuracy: 1e-9)
        XCTAssertEqual(AvailabilitySchedule.off.hoursPerDay, 24)
        XCTAssertTrue(schedule(ScheduleWindow(days: Set(ScheduleDay.allCases), startMinutes: 0, endMinutes: 0)).coversWholeWeek)
        XCTAssertNil(schedule(ScheduleWindow(days: Set(ScheduleDay.allCases), startMinutes: 0, endMinutes: 0)).nextTransition(after: at(25, 12), calendar: calendar))
    }

    func testOverlappingWindowsAcrossTheWeeklyBoundary() throws {
        let s = schedule(ScheduleWindow(days: [.sun], startMinutes: 22 * 60, endMinutes: 90),
                         ScheduleWindow(days: [.mon], startMinutes: 60, endMinutes: 135))
        XCTAssertEqual(s.hoursPerWeek, 4.25, accuracy: 1e-9)
        let closing = try XCTUnwrap(s.nextTransition(after: at(29, 23), calendar: calendar))
        XCTAssertFalse(closing.opens)
        XCTAssertEqual(closing.at, at(30, 2, 15))
    }

    func testTheControllersJSONRoundTripsAndABadTimeIsRefused() throws {
        let json = #"{"enabled":true,"windows":[{"days":["mon","tue","wed","thu","fri"],"start":"22:00","end":"08:00"}]}"#
        let decoded = try JSONDecoder().decode(AvailabilitySchedule.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.windows.first?.controllerArgument, "mon,tue,wed,thu,fri@22:00-08:00")
        XCTAssertEqual(decoded.windows.first?.lengthMinutes, 600)
        let bad = #"{"enabled":true,"windows":[{"days":["mon"],"start":"25:99","end":"08:00"}]}"#
        XCTAssertThrowsError(try JSONDecoder().decode(AvailabilitySchedule.self, from: Data(bad.utf8)))
        XCTAssertNil(ScheduleWindow.minutes(from: "7:5"))
        XCTAssertEqual(ScheduleWindow.minutes(from: "07:30"), 450)
    }

    func testAnEnabledScheduleNeedsAWindowWithDaysButAnOffOneNeedsNothing() {
        XCTAssertTrue(AvailabilitySchedule(enabled: true, windows: []).problems.contains(.noWindows))
        XCTAssertEqual(schedule(ScheduleWindow(days: [], startMinutes: 60, endMinutes: 120)).problems, [.emptyDays(0)])
        XCTAssertTrue(AvailabilitySchedule(enabled: false, windows: []).isSavable)
    }
}

/// Between windows the provider has unloaded and disconnected on purpose. That must read as a choice, never as a fault, and a
/// schedule that is saved but not yet running must not make a healthy provider look idle.
final class ScheduleHealthTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }
    private static let nightly = #"{"enabled":true,"windows":[{"days":["mon","tue","wed","thu","fri","sat","sun"],"start":"22:00","end":"07:00"}]}"#
    private static let allDay = #"{"enabled":true,"windows":[{"days":["mon","tue","wed","thu","fri","sat","sun"],"start":"00:00","end":"00:00"}]}"#

    /// A provider that is running with its model unloaded, as it reads between windows. `saved` is the schedule in the config;
    /// `running` is what the controller says the running provider holds (nil = it can't tell).
    private func snapshot(saved: String = nightly, restartRequired: Bool = false, running: String?? = .some(nightly), warm: Bool = false) -> ProviderSnapshot {
        let runningJSON = running.map { $0 ?? "null" } ?? nil
        let json = """
        {"running":true,"pid":42,"phase":"partial","state_message":"0/1 models warm","configured_models":["gemma-4-26b-qat-4bit"],
         "warm_models":\(warm ? "[\"gemma-4-26b-qat-4bit\"]" : "[]"),"state":{"present":true,"pid_matches":true,"fresh":true},
         "schedule":{"enabled":true,"windows":\(String(saved.dropFirst(#"{"enabled":true,"windows":"#.count).dropLast())) ,
                     "saved_at":1795461826,"restart_required":\(restartRequired)\(runningJSON.map { ",\"running_schedule\":\($0)" } ?? "")}}
        """
        return try! JSONDecoder().decode(ProviderSnapshot.self, from: Data(json.utf8))
    }

    func testTheControllersStatusCarriesTheSchedule() {
        let s = snapshot()
        XCTAssertTrue(s.schedule.schedule.enabled)
        XCTAssertEqual(s.schedule.schedule.windows.count, 1)
        XCTAssertNotNil(s.schedule.savedAt)
        XCTAssertEqual(ProviderSnapshot().schedule.schedule, AvailabilitySchedule.off, "an older controller with no schedule reads as always available")
    }

    func testBetweenWindowsIsOffHoursNotAFault() {
        let health = ProviderHealth.evaluate(snapshot: snapshot(), reachability: .ok, now: at(25, 12), calendar: calendar)
        XCTAssertEqual(health.kind, .offHours)
        XCTAssertFalse(health.needsAttention)
        XCTAssertTrue(health.detail.contains("Opens today at"), health.detail)
        XCTAssertFalse(ReadinessGate.gates(for: snapshot(), now: at(25, 12), calendar: calendar).contains { $0.state == .fail || $0.state == .warn })
    }

    func testInsideAWindowTheProviderIsJudgedOnItsOwnState() {
        // Well after the window opened, with no model loaded, that is a real problem and says so.
        let health = ProviderHealth.evaluate(snapshot: snapshot(), reachability: .ok, now: at(25, 23, 30), calendar: calendar)
        XCTAssertEqual(health.kind, .attention)
        XCTAssertTrue(snapshot().isInScheduledWindow(at: at(25, 23), calendar: calendar))
    }

    func testAWindowThatJustOpenedReadsAsLoadingNotAsAFault() {
        // The provider process is hours old, so its state report says "models not loaded" while the window's first load runs.
        let opening = ProviderHealth.evaluate(snapshot: snapshot(), reachability: .ok, now: at(25, 22, 4), calendar: calendar)
        XCTAssertEqual(opening.kind, .starting)
        XCTAssertEqual(ProviderHealth.evaluate(snapshot: snapshot(), reachability: .ok, now: at(25, 22, 30), calendar: calendar).kind, .attention)
        XCTAssertEqual(ProviderHealth.evaluate(snapshot: snapshot(warm: true), reachability: .ok, now: at(25, 22, 4), calendar: calendar).kind != .offHours, true)
    }

    /// The case that matters most in daily use: tweak the hours while the provider is running. The edit waits for a restart, and until
    /// then the provider keeps enforcing the old windows, so off-hours and the sleep guard must follow those, not the unsaved edit.
    func testAnEditWaitingForARestartLeavesTheRunningHoursInCharge() {
        // Running: nightly. Saved edit: all day. At noon the provider is still (correctly) between windows.
        let editing = snapshot(saved: Self.allDay, restartRequired: true, running: .some(Self.nightly))
        XCTAssertTrue(editing.isInScheduledOffHours(at: at(25, 12), calendar: calendar))
        XCTAssertFalse(editing.isInScheduledWindow(at: at(25, 12), calendar: calendar))
        XCTAssertEqual(ProviderHealth.evaluate(snapshot: editing, reachability: .ok, now: at(25, 12), calendar: calendar).kind, .offHours)
        XCTAssertTrue(editing.isInScheduledWindow(at: at(25, 23), calendar: calendar))
    }

    func testWhenTheRunningHoursCantBeKnownNothingIsClaimed() {
        // A schedule saved by something else after the provider started: the hours in force are unknown, so no "off-hours" and no sleep guard.
        let unknown = snapshot(restartRequired: true, running: .some(nil))
        XCTAssertFalse(unknown.isInScheduledOffHours(at: at(25, 12), calendar: calendar))
        XCTAssertFalse(unknown.isInScheduledWindow(at: at(25, 23), calendar: calendar))
        XCTAssertNotEqual(ProviderHealth.evaluate(snapshot: unknown, reachability: .ok, now: at(25, 12), calendar: calendar).kind, .offHours)
    }

    func testAStoppedProviderIsStoppedWhateverTheClockSays() {
        var stopped = snapshot()
        stopped.running = false
        XCTAssertEqual(ProviderHealth.evaluate(snapshot: stopped, reachability: .ok, now: at(25, 12), calendar: calendar).kind, .stopped)
    }

    func testBaseRewardNamesTheScheduleRatherThanAMissingModel() {
        let blockers = BaseReward.blockers(memoryGB: 64, providerRunning: true, modelLoaded: false, accountLinked: true,
                                           macOSMajor: 27, capacityCheckFailed: false, outsideSchedule: true)
        XCTAssertEqual(blockers, [.outsideSchedule])
    }
}
