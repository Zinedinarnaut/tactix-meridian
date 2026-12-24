// Launch a new instance through the same OS path for each installed browser.
// Do not attach to an existing user's personal browser or debug their pages.
import AppKit
let args = CommandLine.arguments
precondition(args.count == 5)
let atlas = args[1] == "Atlas"
let bundle = URL(fileURLWithPath: args[2], isDirectory: true)
let home = URL(fileURLWithPath: args[3], isDirectory: true).resolvingSymlinksInPath()
let profile = home.appendingPathComponent("chromium", isDirectory: true)
let target = URL(string: args[4])!
guard target.host == "127.0.0.1", target.scheme == "http", home.lastPathComponent.hasPrefix("pair-"),
      !FileManager.default.fileExists(atPath: profile.path),
      FileManager.default.fileExists(atPath: home.appendingPathComponent(".trial").path) else { exit(3) }
let conf = NSWorkspace.OpenConfiguration()
conf.createsNewApplicationInstance = true
conf.promptsUserIfNeeded = false
conf.environment = ["CFFIXED_USER_HOME": home.path, "HOME": home.path, "NATIVE_CHROME_USER_DATA_DIR": profile.path]
var flags = ["--disable-popup-blocking", "--use-mock-keychain", "--no-first-run", "--no-default-browser-check", "--disable-background-networking"]
if !atlas {
    // Match the Meridian page area (1380 × 784 on the macOS 27 Retina display).
    flags += ["--user-data-dir=" + profile.path, "--window-size=1380,871", "--disable-search-engine-choice-screen"]
}
conf.arguments = flags
let workspace = NSWorkspace.shared
let start = Date().timeIntervalSince1970 * 1000
workspace.open([target], withApplicationAt: bundle, configuration: conf) { app, error in
    guard let app = app, error == nil else {
        fputs("Unable to launch isolated application.\n", stderr)
        exit(2)
    }
    print(app.processIdentifier, start)
    exit(0)
}
RunLoop.main.run()
