import SwiftUI
import ServiceManagement
import DarkbloomKit

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var prefs: Preferences
    @State private var loginState = LoginItem.state
    @State private var launchError: String?
    @State private var folderNote: String?
    @State private var vendorVersion: String?
    init(model: AppModel) {
        self.model = model
        _prefs = ObservedObject(wrappedValue: model.preferences)
    }

    /// With the KeepAlive LaunchAgent installed, a second login item would just lose the
    /// single-instance lock and be respawned forever.
    private var agentInstalled: Bool { LoginItem.agentInstalled }

    private var inBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    private var loginMessage: String? {
        if let launchError { return launchError }
        if loginState == .needsApproval { return "Allow BloomBar in System Settings → General → Login Items." }
        if prefs.openAtLogin && loginState == .off { return "BloomBar will try again at next launch." }
        return nil
    }

    var body: some View {
        DetailPage(model: model, title: "Settings") {
            SectionTitle("Menu bar")
            Card {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("Icon").font(.headline)
                    HStack(spacing: Theme.Space.s) {
                        ForEach(Brand.MarkStyle.allCases) { style in IconTile(style: style, selected: prefs.menuBarIcon == style) { prefs.menuBarIcon = style } }
                    }
                    Text("The badge shows provider status.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Card {
                VStack(spacing: Theme.Space.s) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Menu bar display")
                            Text(prefs.menuBarDisplay.description)
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                                .help(prefs.menuBarDisplay.description)
                        }
                        Spacer(minLength: Theme.Space.m)
                        Picker("", selection: $prefs.menuBarDisplay) {
                            ForEach(Preferences.MenuBarDisplay.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.menu).frame(width: 208).accessibilityLabel("Menu bar display")
                    }
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Menu card")
                            Text(prefs.menuCard.description)
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                                .help(prefs.menuCard.description)
                        }
                        Spacer(minLength: Theme.Space.m)
                        Picker("", selection: $prefs.menuCard) {
                            ForEach(Preferences.MenuCard.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.menu).frame(width: 208).accessibilityLabel("Menu card")
                    }
                }
            }
            SectionTitle("Appearance")
            Card {
                VStack(spacing: Theme.Space.s) {
                    Toggle(isOn: $prefs.christmasSnow) {
                        Text("Holiday animations").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Divider()
                    Toggle(isOn: $prefs.animateGPU) {
                        Text("Animate GPU changes").frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .toggleStyle(.switch).controlSize(.mini)
                .font(.body)
            }
            SectionTitle("General")
            Card {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    if inBundle && agentInstalled && !model.isDemo {
                        Text("Opens at login via the io.darkbloom.control LaunchAgent.").font(.system(size: 11)).foregroundStyle(.secondary)
                    } else if inBundle && !model.isDemo {
                        HStack {
                            Toggle("Open BloomBar when I log in", isOn: $prefs.openAtLogin)
                                .fixedSize()
                                .onChange(of: prefs.openAtLogin) { wanted in
                                    launchError = LoginItem.apply(wanted)
                                    loginState = LoginItem.state
                                }
                            if let loginMessage {
                                Spacer(minLength: 8)
                                Text(loginMessage).font(.caption).foregroundStyle(.orange)
                                    .lineLimit(1).minimumScaleFactor(0.85).help(loginMessage)
                            }
                        }
                    }
                    Toggle("Alert me to provider issues", isOn: $prefs.notificationsEnabled)
                    Toggle("Refresh public rates automatically", isOn: $prefs.refreshPricingOnOpen)
                        .help("Refresh at launch and when opening BloomBar after an hour.")
                    Toggle("Download model files in parallel", isOn: $prefs.fastDownloads)
                        .help("Files are verified after downloading.")
                    Divider()
                    Toggle("Keep daily totals for 90 days", isOn: $prefs.keepDailyTotals)
                        .help("Save daily hours, usage estimates and public trends on this Mac.")
                    Button("Delete saved history…") {
                        model.confirmation = Confirmation(
                            title: "Delete saved history?",
                            message: "This removes the saved daily totals and saved peer snapshots from this Mac. The Estimator starts tracking again from now. It can't be undone.",
                            confirmLabel: "Delete") { model.earnings.clearSavedHistory() }
                    }.controlSize(.small).padding(.leading, 20)
                }
            }
            SectionTitle("This Mac")
            Card {
                VStack(spacing: 6) {
                    KeyValueRow(key: "Control folder", value: model.paths.root?.path ?? "Not found",
                                tone: model.paths.root == nil ? .caution : nil)
                    HStack {
                        Button("Choose Folder…", action: chooseControlFolder).disabled(model.isDemo).controlSize(.small)
                        if folderNote != nil { Button("Quit to Apply") { NSApp.terminate(nil) }.controlSize(.small) }
                        Spacer()
                    }
                    if let folderNote { Text(folderNote).font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                    KeyValueRow(key: "Provider config", value: model.paths.config?.path ?? Fmt.dash)
                    KeyValueRow(key: "Darkbloom install", value: vendorText)
                    KeyValueRow(key: "App data", value: model.paths.supportDirectory.path)
                }
                .textSelection(.enabled)
            }
            SectionTitle("Privacy")
            Text("Local metrics and errors expire after 24 hours. Daily totals are optional. Disconnect your wallet to remove its key from Keychain. BloomBar never reads prompts, replies or the saved provider token.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SectionTitle("About")
            Card {
                HStack(alignment: .center, spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("BloomBar").font(.title2.bold())
                            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                                Text(version).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Text("An open-source Mac app built by the Darkbloom community.")
                        Text("Independent of Darkbloom and Eigen Labs.")
                            .font(.callout).foregroundStyle(.secondary)
                        HStack(spacing: 18) {
                            Link(destination: URL(string: "https://x.com/darkbloomai")!) {
                                HStack(spacing: 5) {
                                    MarkView(size: 14, style: .darkbloom).accessibilityHidden(true)
                                    Text("Darkbloom on X")
                                }
                            }
                            Link(destination: URL(string: "https://github.com/New-Retr0/BloomBar")!) {
                                Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                            }
                        }
                        .padding(.top, 4)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .toggleStyle(.checkbox)
        .onAppear { loginState = LoginItem.state }
        .task { if let binary = model.paths.vendorBinary { vendorVersion = await VendorLocator.version(binary: binary) } }
    }

    private var vendorText: String {
        guard let binary = model.paths.vendorBinary else { return "Not found" }
        let app = binary.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.path + (vendorVersion.map { " (v\($0))" } ?? "")
    }

    /// Remembers a control folder (the one holding bin/darkbloom-provider). Applied on next launch.
    private func chooseControlFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose the Darkbloom control folder (it contains bin/darkbloom-provider)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard FileManager.default.isExecutableFile(atPath: url.appendingPathComponent("bin/darkbloom-provider").path) else {
            folderNote = "That folder doesn't contain bin/darkbloom-provider."
            return
        }
        UserDefaults.standard.set(url.path, forKey: "controlRoot")
        folderNote = "Saved. Quit and reopen BloomBar to use it."
    }

}

/// One selectable icon option, previewed at the size it appears in the menu bar and larger.
private struct IconTile: View {
    let style: Brand.MarkStyle
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 6) {
                MarkView(size: 30, style: style)
                    .frame(width: 64, height: 44)
                    .opacity(style.isAvailable ? 1 : 0.3)
                Text(style.isAvailable ? style.title : "\(style.title) · n/a").font(.system(size: 11))
            }
            .padding(.vertical, 8).padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(selected ? 0.10 : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 0.5))
        }
        .buttonStyle(.plain)
        .disabled(!style.isAvailable)
        .accessibilityLabel("\(style.title) icon")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(style.isAvailable ? style.title : "The Darkbloom mark isn't included in this build.")
    }
}
