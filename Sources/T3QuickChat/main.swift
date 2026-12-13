import AppKit

// `t3qc` runs this binary with `cli` first: answer on the command line and don't start the app.
if CommandLine.arguments.dropFirst().first == "cli" {
    exit(CLI.run(Array(CommandLine.arguments.dropFirst(2))))
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
