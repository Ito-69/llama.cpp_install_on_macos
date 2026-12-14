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

if failures > 0 { exit(1) }
print("all shell profile checks passed")
