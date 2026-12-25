import Foundation

/// Turns setup facts into the issues that stop Start from possibly working. Nothing is
/// executed: this is why a fresh Mac sees "set up" instead of a Start button that can only fail.
public enum SetupPreflight {
    public static func issues(paths: AppPaths, fileManager fm: FileManager = .default) -> [SetupIssue] {
        issues(facts: SetupFacts.detect(paths: paths, fileManager: fm))
    }

    public static func issues(facts: SetupFacts) -> [SetupIssue] {
        guard facts.controllerFound else { return [] }          // reported as .missing instead
        var issues: [SetupIssue] = []
        if !facts.vendorInstalled {
            issues.append(SetupIssue(
                id: "vendor", title: "Darkbloom isn't installed",
                detail: "The signed Darkbloom provider wasn't found on this Mac.",
                suggestion: "Install Darkbloom from darkbloom.dev, then reopen this app."))
        }
        if !facts.serviceInstalled {
            issues.append(SetupIssue(
                id: "launchagents", title: "Provider service not set up",
                detail: "The provider's launchd service and watchdog aren't installed on this Mac.",
                suggestion: "Start can't work until they are."))
        }
        return issues
    }
}
