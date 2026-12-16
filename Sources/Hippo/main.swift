import AppKit
import HippoApp
import HippoCore

// Hippo is a plain AppKit application. A top-level bootstrap keeps the
// binary runnable both from `swift run` and from an assembled .app bundle.
// The interface language must be set before AppKit loads any strings.
AppLanguage.apply()

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
