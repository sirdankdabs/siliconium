"""Run the real presentation methods against window doubles without opening an app."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'app/Sources/Siliconium/Model.swift').read_text()
methods = source[source.index("    private func showSetupNote("):source.index("    private func mainWindow()")]
assert 'try p.run()\n            if stepAside { showSetupNote' in source
fixture = r"""
import Foundation
import CoreGraphics

struct NSScreen {
    let visibleFrame: CGRect
    static var main: NSScreen?
    static var screens: [NSScreen] = []
}
enum Style { case nonactivatingPanel, borderless, fullScreen }
enum Flag { case floating, canJoinAllSpaces, fullScreenAuxiliary, clear, buffered }
class SetupNoteModel { var hint = ""; var step = "" }
struct SetupNoteView { let model: SetupNoteModel; let heightChanged: (CGFloat) -> Void; let showApp: () -> Void }
class NSHostingView {
    enum Sizing { case intrinsicContentSize }
    var sizingOptions = [Sizing]()
    var intrinsicContentSize = CGSize(width: 360, height: 105.5)
    let rootView: SetupNoteView
    init(rootView: SetupNoteView) { self.rootView = rootView }
}
class NSPanel {
    static var canShow = true
    var frame: CGRect
    var isReleasedWhenClosed = true, hidesOnDeactivate = true
    var level = Flag.floating, collectionBehavior = [Flag]()
    var isOpaque = true, backgroundColor = Flag.clear, hasShadow = false, isMovableByWindowBackground = false
    var isVisible = false
    var contentView: NSHostingView?
    init(contentRect: CGRect, styleMask: [Style], backing: Flag, defer deferred: Bool) {
        frame = contentRect
        precondition(styleMask.contains(.nonactivatingPanel))
    }
    func setFrameTopLeftPoint(_ point: CGPoint) { frame.origin = CGPoint(x: point.x, y: point.y - frame.height) }
    func setFrame(_ rect: CGRect, display: Bool) { frame = rect }
    func orderFrontRegardless() { isVisible = NSPanel.canShow }
    func orderOut(_ sender: Any?) { isVisible = false }
}
class Window {
    var screen: NSScreen?
    var isVisible = true
    var styleMask = [Style]()
    var onHide: (() -> Void)?
    func orderOut(_ sender: Any?) { onHide?(); isVisible = false }
}
class Test {
    var progress: String? = "Setting up Plutonium"
    var setupNote: NSPanel?
    var setupNoteModel: SetupNoteModel?
    let window = Window()
    func mainWindow() -> Window? { window }
    func showMainWindow() { dismissSetupNote(); window.isVisible = true }
""" + methods + r"""
    func run() {
        showSetupNote()
        precondition(window.isVisible && setupNote == nil)
        NSScreen.main = NSScreen(visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1010))
        window.screen = NSScreen(visibleFrame: CGRect(x: -1440, y: -80, width: 1440, height: 810))
        NSPanel.canShow = false
        showSetupNote()
        precondition(window.isVisible)
        NSPanel.canShow = true
        window.styleMask = [.fullScreen]
        showSetupNote()
        precondition(window.isVisible && setupNote?.isVisible == true)
        window.styleMask = []
        window.onHide = { [weak self] in precondition(self?.setupNote?.isVisible == true) }
        showSetupNote(hint: "hint")
        let panel = setupNote!
        precondition(!window.isVisible && !panel.hidesOnDeactivate && !panel.isReleasedWhenClosed)
        precondition(panel.frame.maxX == -20 && panel.frame.maxY == 710)
        precondition(panel.frame.height == 106)
        panel.contentView!.rootView.heightChanged(131.4)
        precondition(panel.frame.height == 132 && panel.frame.maxY == 710 && panel.frame.maxX == -20)
        panel.contentView!.rootView.heightChanged(101)
        precondition(panel.frame.height == 101 && panel.frame.maxY == 710)
        precondition(panel.contentView?.rootView.model.step == progress && setupNoteModel?.hint == "hint")
        panel.contentView!.rootView.showApp()
        precondition(window.isVisible && !panel.isVisible && setupNote == nil && setupNoteModel == nil)
        window.screen = NSScreen(visibleFrame: CGRect(x: 0, y: 0, width: 200, height: 200))
        showSetupNote()
        precondition(window.isVisible)
    }
}
Test().run()
"""
with tempfile.TemporaryDirectory() as folder:
    path = Path(folder) / 'check.swift'
    path.write_text(fixture)
    subprocess.run(['swiftc', str(path), '-o', str(path.with_suffix(''))], check=True)
    subprocess.run([str(path.with_suffix(''))], check=True)
print('Plutonium note positioning, inactive panels, presentation order and fallback passed')
