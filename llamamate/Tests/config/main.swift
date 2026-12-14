// Tests for ServerConfig. Usage: config-test REPO_ROOT
import Foundation

var failures = 0
func check(_ name: String, _ got: String, _ want: String) {
    if got == want { print("ok    \(name)") } else {
        print("FAIL  \(name)\n      got:  \(got.debugDescription)\n      want: \(want.debugDescription)")
        failures += 1
    }
}
let root = CommandLine.arguments[1]
func file(_ path: String) -> String { try! String(contentsOfFile: root + "/" + path, encoding: .utf8) }

// The app, the installer and the start script must agree on keys and defaults.
let installer = file("install-llama.sh")
let table = installer.components(separatedBy: "\nSETTINGS='")[1].components(separatedBy: "'")[0]
    .components(separatedBy: "\n").map { $0.components(separatedBy: "|") }
let defaults = ServerConfig()
check("installer: same settings, order and defaults as the app",
      table.map { "\($0[0])=\($0[2])" }.joined(separator: "\n"),
      ServerConfig.settings.map { "\($0.key)=\(defaults[keyPath: $0.value])" }.joined(separator: "\n"))
check("every property of ServerConfig is saved",
      String(ServerConfig.settings.count), String(Mirror(reflecting: defaults).children.count))

let byKey = Dictionary(uniqueKeysWithValues: table.map { ($0[0], $0[2]) })
var checked = 0
for line in file("llamamate/Resources/llama-server-start.sh").components(separatedBy: "\n") where line.hasPrefix("san ") {
    let words = line.split(separator: " ").map(String.init)
    let value = words[2].replacingOccurrences(of: "\"", with: "")
    // Empty PARALLEL is the app's default and means 1.
    let want = words[1] == "PARALLEL" ? "1" : byKey[words[1]] ?? "(unknown setting)"
    if value != want { check("start script: default of \(words[1])", value, want) }
    checked += 1
}
check("start script: defaults found", String(checked > 5), "true")

// Round trip, including characters bash would expand.
var c = ServerConfig()
for (i, s) in ServerConfig.settings.enumerated() { c[keyPath: s.value] = "v\(i) \"q\" $HOME `id` \\ x=y" }
let existing = "LLAMA_VERSION=\"b1\"\nPORT=\"1\"\n# note\n  export EXTRA_ARGS=\"-np 1\"\n1BAD=x\n"
let written = c.fileContent(replacing: existing)
check("round trip", String(ServerConfig(fileContent: written) == c), "true")
check("unmanaged lines are kept once",
      written.components(separatedBy: "LlamaMate) ──\n").last!, "LLAMA_VERSION=\"b1\"\n  export EXTRA_ARGS=\"-np 1\"\n")
check("writing twice changes nothing", c.fileContent(replacing: written), written)
check("line breaks can't add a line", ShellQuoting.escape("a\nPORT=1\r"), "a PORT=1")

// bash reads back exactly what was written.
let path = NSTemporaryDirectory() + "llamamate-conf-\(ProcessInfo.processInfo.processIdentifier)"
try! written.write(toFile: path, atomically: true, encoding: .utf8)
let bash = Process(), pipe = Pipe()
bash.executableURL = URL(fileURLWithPath: "/bin/bash")
bash.arguments = ["-c", "source \"$1\"; printf %s \"$API_KEY\"", "-", path]
bash.standardOutput = pipe
try! bash.run()
check("bash reads the same value", String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), c.apiKey)
try? FileManager.default.removeItem(atPath: path)

let old = ServerConfig(fileContent: "PORT=9000\nMTP=\"\"\nCTK=\nOTHER=1\n")
check("unquoted, empty and missing values", "\(old.port) \(old.mtp) \(old.ctk) \(old.ngl)", "9000 auto q8_0 99")

// Profiles.
func profile(_ name: String, _ appleSilicon: Bool) -> String {
    var c = ServerConfig(); c.port = "9000"
    c.applyProfile(name, appleSilicon: appleSilicon, performanceCores: 8)
    return [c.profile, c.ngl, c.fa, c.ctk, c.ctv, c.batchSize, c.threads, c.port].joined(separator: " ")
}
check("fast, Apple Silicon", profile("fast", true), "fast 99 1 q8_0 q8_0 2048 8 9000")
check("balanced, Apple Silicon", profile("balanced", true), "balanced 99 1 q8_0 q8_0 2048 8 9000")
check("accurate, Apple Silicon", profile("accurate", true), "accurate 99 0 f16 f16 2048 8 9000")
check("fast, Intel", profile("fast", false), "fast 1 0 f16 f16 2048 0 9000")
check("balanced, Intel", profile("balanced", false), "balanced 0 0 f16 f16 2048 0 9000")
check("accurate, Intel", profile("accurate", false), "accurate 0 0 f16 f16 2048 0 9000")

if failures > 0 { exit(1) }
print("all settings checks passed")
