import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    RegisterGeneratedPlugins(registry: flutterViewController)
    super.awakeFromNib()

    self.contentMinSize = NSSize(width: 680, height: 500)
    if let visible = NSScreen.main?.visibleFrame {
      let width = min(1120, visible.width * 0.92)
      let height = min(760, visible.height * 0.9)
      self.setContentSize(NSSize(width: width, height: height))
    } else {
      self.setContentSize(NSSize(width: 1120, height: 760))
    }
    self.center()
  }

  override func restoreState(with coder: NSCoder) {
    // Always start at the comfortable default window size instead of
    // restoring an old frame from a previous app version.
  }
}
