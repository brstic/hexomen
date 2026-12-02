import AppKit

// Automated launches (tests, benchmarks) must not restore windows from earlier runs. Set the
// preference in-process rather than via a "-ApplePersistenceIgnoreState YES" argument, whose "YES"
// AppKit may otherwise try to open as a document.
// Our launch options take values ("-dumpState /tmp/x", "-windowSize 1280x800"). AppKit would otherwise try to
// open every non-option argument as a document and show "could not be opened" alerts. Documents passed by
// Finder / `open` arrive through Apple Events and are unaffected.
UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])

let automationFlags = ["-uiTestHeadless", "-openFile", "-script", "-benchmarkFile", "-importHex", "-importSRec", "-openSnapshot", "-dumpState"]
if CommandLine.arguments.contains(where: automationFlags.contains) {
    UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true]) // registration domain: never persisted
}

let app = HexomenApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
