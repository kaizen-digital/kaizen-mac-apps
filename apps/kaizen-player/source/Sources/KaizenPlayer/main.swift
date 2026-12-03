import AppKit

let arguments = CommandLine.arguments
if SelfTest.wants(arguments) {
    exit(SelfTest.run(arguments))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
