"""Exercise the app's startup and Help routing without opening a window or asking for access."""
from pathlib import Path
import subprocess
import tempfile

sources = Path(__file__).resolve().parents[1] / "app/Sources/Siliconium"
model = (sources / "Model.swift").read_text()
controllers = (sources / "ControllerSupport.swift").read_text()
views = (sources / "Views.swift").read_text()
welcome = (sources / "Welcome.swift").read_text()
watcher = (sources / "GameWindowWatcher.swift").read_text()
root_view = views[views.index("struct RootView:"):views.index("private struct DarkWindowAppearance:")]
assert "checkBluetoothController(" not in root_view and "askMicrophoneOnce(" not in root_view
# Zero unconditional Microphone launch prompts in Model.swift: all launch paths
# must route through ControllerDiagnostics.shouldRequestMicrophoneBeforeLaunch.
assert "AVCaptureDevice.requestAccess(for: .audio)" not in model
assert "requestMicrophoneBeforeLaunchIfNeeded(" in model
assert 'env["SIL_MIC_CAPTURE"] = ControllerDiagnostics.silMicCaptureEnvValue(' in watcher
# First-launch onboarding starts with Permissions and exposes standalone PermissionsSheet.
assert "@State private var page = Page.permissions" in welcome
assert "struct PermissionsSheet: View" in welcome
assert 'Button("Permissions…") { AppState.shared.openPermissions() }' in views
assert 'Label("Permissions…", systemImage: "hand.raised")' in views


def section(start, end):
    pos = model.index(start)
    return model[pos:model.index(end, pos)]


startup = section("    private var canPresentWelcome:", "    nonisolated static func releaseNotes(")
enqueue = section("    func enqueueExternalCommand(", "    func hideMainWindowForDirectLaunch()")
version = section("    nonisolated static func isNewer(", "    private func installUpdate(")
input_help = controllers[controllers.index("    func refreshInputHelp("):controllers.index("    func checkBluetoothController(")]
fixture = r"""
import Foundation

enum Paths {
    static let home = URL(fileURLWithPath: CommandLine.arguments[1])
    static var settings: URL { home.appendingPathComponent("settings.conf") }
    static var isCustomHome = false
}
class UserDefaults {
    static let standard = UserDefaults()
    var values = [String: String]()
    func string(forKey key: String) -> String? { values[key] }
    func set(_ value: String, forKey key: String) { values[key] = value }
}
struct Window { var attachedSheet: Bool? }
struct Target { var stayOpen: Bool? }
let kIOHIDAccessTypeGranted = 0
let kIOHIDAccessTypeDenied = 1
let kIOHIDAccessTypeUnknown = 2
enum BluetoothControllerAccess {
    static var status = kIOHIDAccessTypeUnknown
    static var pads: [String] = []
    static func connected() -> [String] { pads }
    static func conflictingMouseTapApps() -> [String] { ["Mouse utility"] }
}
enum LaunchCommand {
    case openTab, play(Target), playShorthand(String, String?, String?, Bool, String?, String?, Bool?)
}
class Session {
    var appVersion = "1.5.5"
    var running, progress, error, settingsGame, steamSettingsTarget, whatsNew: String?
    var isDirectLaunchSession = false, openedExternally = false, directLaunchAutoClose = false
    var showWelcome = false, showAppUpdateSheet = false, showDisplayInfo = false
    var engineInstalled = false, visible = true
    var userSawMainWindow = true, bo2SessionActive = false, didOfferBluetoothAccess = false
    var inputHelpTitle: String?
    var pendingExternalCommand: LaunchCommand?
    func mainWindow() -> Window? { visible ? Window() : nil }
    func showMainWindow() { visible = true }
    func hideMainWindowForDirectLaunch() { visible = false }
    static func releaseNotes(for version: String) -> String? { version }
""" + startup + enqueue + version + input_help + r"""
}
let defaults = UserDefaults.standard
let first = Session()
first.showStartupSheet()
precondition(first.showWelcome && first.whatsNew == nil)
first.refreshInputHelp()
precondition(first.inputHelpTitle == nil)
first.showWelcome = false
first.refreshInputHelp()
precondition(first.inputHelpTitle?.contains("mouse") == true)
BluetoothControllerAccess.pads = ["Wireless controller"]
first.refreshInputHelp()
precondition(first.inputHelpTitle?.contains("Bluetooth") == true)
BluetoothControllerAccess.status = kIOHIDAccessTypeGranted
first.refreshInputHelp()
precondition(first.inputHelpTitle == nil)
BluetoothControllerAccess.status = kIOHIDAccessTypeDenied
BluetoothControllerAccess.pads = []
first.refreshInputHelp()
precondition(first.inputHelpTitle == nil)
BluetoothControllerAccess.pads = ["Wireless controller"]
first.refreshInputHelp()
precondition(first.inputHelpTitle?.contains("Bluetooth") == true)
defaults.set(first.appVersion, forKey: "siliconiumBluetoothDeniedDismissedVersion")
first.refreshInputHelp()
precondition(first.inputHelpTitle == nil)
first.appVersion = "1.6.0"
first.refreshInputHelp()
precondition(first.inputHelpTitle?.contains("Bluetooth") == true)
first.appVersion = "1.5.5"
defaults.values.removeValue(forKey: "siliconiumBluetoothDeniedDismissedVersion")
BluetoothControllerAccess.status = kIOHIDAccessTypeGranted
first.refreshInputHelp()
precondition(first.inputHelpTitle == nil)
first.showStartupSheet()
precondition(!first.showWelcome)
let next = Session()
next.showStartupSheet()
precondition(!next.showWelcome && next.whatsNew == nil)
next.visible = false
next.openWelcomeFromHelp()
precondition(next.visible && next.showWelcome)
next.enqueueExternalCommand(.openTab, coldLaunch: false)
precondition(!next.showWelcome)
let upgrade = Session()
upgrade.appVersion = "1.5.6"
upgrade.showStartupSheet()
upgrade.openWelcomeFromHelp()
precondition(!upgrade.showWelcome && upgrade.whatsNew == "1.5.6")
defaults.values = [:]
for cmd in [LaunchCommand.openTab, .play(Target()), .playShorthand("bo2", "mp", nil, false, nil, nil, nil)] {
    let launch = Session()
    launch.enqueueExternalCommand(cmd, coldLaunch: true)
    launch.showStartupSheet()
    precondition(!launch.showWelcome && launch.whatsNew == nil && defaults.values.isEmpty)
}
defaults.values["openSettings"] = "bo1"
let settings = Session()
settings.showStartupSheet()
precondition(!settings.showWelcome && defaults.values["lastRunVersion"] == nil)
defaults.values = [:]
let installed = Session()
installed.engineInstalled = true
installed.showStartupSheet()
precondition(!installed.showWelcome)
defaults.values = [:]
try Data().write(to: Paths.settings)
let legacy = Session()
legacy.showStartupSheet()
precondition(!legacy.showWelcome && legacy.whatsNew == legacy.appVersion)
try FileManager.default.removeItem(at: Paths.settings)
Paths.isCustomHome = true
let preview = Session(), repeated = Session()
preview.appVersion = "2.0"
preview.showStartupSheet()
repeated.showStartupSheet()
precondition(preview.showWelcome && !repeated.showWelcome && defaults.values["lastRunVersion"] == "1.5.5")
print("Welcome, Help, shortcuts, upgrade notes and isolated profiles passed")
"""

with tempfile.TemporaryDirectory() as tmp:
    script = Path(tmp) / "main.swift"
    script.write_text(fixture)
    subprocess.run(["swift", str(script), tmp], check=True)
