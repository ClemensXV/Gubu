import AppKit
import GubuApp
import GubuCore
import GubuUI

// Gubu is a plain AppKit application. A top-level bootstrap keeps the
// binary runnable both from `swift run` and from an assembled .app bundle.
// The interface language must be set before AppKit loads any strings.
AppLanguage.apply()

let application = GubuApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
