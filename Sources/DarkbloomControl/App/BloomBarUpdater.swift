import SwiftUI
#if BLOOMBAR_SPARKLE
import Sparkle
#endif

struct BloomBarUpdateButton: View {
    let model: AppModel

    var body: some View {
        #if BLOOMBAR_SPARKLE
        Button("Check for Updates…") {
            BloomBarUpdater.shared.check()
        }
        .disabled(model.isDemo || model.isBusy || !BloomBarUpdater.configured)
        #else
        Link("Releases", destination: URL(string: "https://github.com/New-Retr0/BloomBar/releases/latest")!)
        #endif
    }
}

#if BLOOMBAR_SPARKLE
@MainActor
private final class BloomBarUpdater {
    static let shared = BloomBarUpdater()
    static let configured: Bool = {
        guard let info = Bundle.main.infoDictionary,
              let key = info["SUPublicEDKey"] as? String,
              Data(base64Encoded: key)?.count == 32 else { return false }
        return info["SUFeedURL"] as? String == "https://github.com/New-Retr0/BloomBar/releases/latest/download/appcast.xml"
            && info["SURequireSignedFeed"] as? Bool == true
            && info["SURequireFeedBundleIdentifier"] as? Bool == true
            && info["SUVerifyUpdateBeforeExtraction"] as? Bool == true
            && info["SUSignedFeedFailureExpirationInterval"] as? Int == 0
            && info["SUEnableAutomaticChecks"] as? Bool == false
    }()

    // Create Sparkle only on explicit request. Keep it alive if Settings closes.
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    func check() {
        guard Self.configured, controller.updater.canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
    }
}
#endif
