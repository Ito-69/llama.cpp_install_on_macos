// ShellProfile test. Usage: profile-test <path to install-llama.sh>
import Foundation

var failures = 0
func check(_ name: String, _ got: String, _ want: String) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name)\n--- got\n\(got)\n--- want\n\(want)"); failures += 1 }
}

// Use the block exactly as the installer writes it, so the two can't drift apart.
let script = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let start = script.range(of: "cat >> \"$rc\" <<'EOF'\n")!.upperBound
let block = String(script[start..<script.range(of: "\nEOF\n", range: start..<script.endIndex)!.lowerBound]) + "\n"
precondition(block.contains(ShellProfile.marker))

let before = "alias a=b\n"
let clean = ShellProfile.removingInstallerBlock
check("block at end of file", clean(before + block), before)
check("user lines directly after the block are kept",
      clean(before + block + "export KEY=1\neval \"$(starship init zsh)\"\n\nalias z=1\n"),
      before + "export KEY=1\neval \"$(starship init zsh)\"\n\nalias z=1\n")
check("blank line after the block is kept", clean(before + block + "\nalias z=1\n"), before + "\nalias z=1\n")
check("same export elsewhere is kept",
      clean("export PATH=\"$HOME/.local/bin:$PATH\"\n" + block), "export PATH=\"$HOME/.local/bin:$PATH\"\n")
check("file without the block is unchanged", clean("\n\nx\n\n"), "\n\nx\n\n")

// FileHash: more than one 8 MB chunk, checked against shasum's result.
let path = NSTemporaryDirectory() + "llamamate-hash-\(ProcessInfo.processInfo.processIdentifier)"
FileManager.default.createFile(atPath: path, contents: Data(repeating: 0x61, count: 20 * 1024 * 1024 + 7))
defer { try? FileManager.default.removeItem(atPath: path) }
let shasum = Process()
shasum.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
shasum.arguments = ["-a", "256", path]
let pipe = Pipe(); shasum.standardOutput = pipe
try! shasum.run()
let expected = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).prefix(64)
check("sha256 matches shasum", FileHash.sha256(path: path) ?? "nil", String(expected))
check("sha256 stops when cancelled", FileHash.sha256(path: path, isCancelled: { true }) ?? "nil", "nil")
check("sha256 of a missing file", FileHash.sha256(path: path + "-none") ?? "nil", "nil")

if failures > 0 { try? FileManager.default.removeItem(atPath: path); exit(1) }
print("all shell profile checks passed")
