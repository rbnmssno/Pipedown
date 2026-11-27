import AppKit

// Development modes that print and leave.
if DevTools.run() { exit(0) }

// One Pipedown at a time: a second one would take the same apps' sound again.
let twins = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "app.pipedown.Pipedown")
if twins.contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) { exit(0) }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
