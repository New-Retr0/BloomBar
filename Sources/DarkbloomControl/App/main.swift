import AppKit

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate(options: LaunchOptions())
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
