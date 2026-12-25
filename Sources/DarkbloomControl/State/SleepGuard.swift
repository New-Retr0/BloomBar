import Foundation
import IOKit.pwr_mgt

/// Holds one "don't idle-sleep" assertion while a scheduled window is open, and nothing otherwise.
///
/// This stops the Mac sleeping because it has been idle; it can't wake a Mac that is already asleep, and it doesn't stop a
/// laptop sleeping when its lid is closed (unless it's plugged in with a display attached). The assertion goes away on its own if
/// the app quits or crashes.
@MainActor
final class SleepGuard {
    private var assertion: IOPMAssertionID = 0
    private(set) var isHolding = false

    func set(holding wanted: Bool, reason: String = "Darkbloom is inside a scheduled availability window") {
        if wanted, !isHolding {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
            if result == kIOReturnSuccess { assertion = id; isHolding = true }
        } else if !wanted, isHolding {
            IOPMAssertionRelease(assertion)
            assertion = 0
            isHolding = false
        }
    }

    deinit { if isHolding { IOPMAssertionRelease(assertion) } }
}
