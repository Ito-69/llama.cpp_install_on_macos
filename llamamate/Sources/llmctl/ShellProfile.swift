import Foundation

/// Edits to the user's shell profile (~/.zshrc, ~/.bash_profile, ~/.profile).
enum ShellProfile {
    static let marker = "# llama.cpp (install-llama.sh)"

    /// The lines configure_shell() in install-llama.sh writes after the marker.
    private static let installerLines: Set<String> = [
        #"export PATH="$HOME/.local/bin:$PATH""#,
        #"export DYLD_LIBRARY_PATH="$HOME/.local/lib:$DYLD_LIBRARY_PATH""#,
    ]

    /// Removes the installer's block and nothing else: the marker, the exact
    /// lines we wrote directly below it, and the blank line we put above it.
    /// Anything the user added right after the block is kept.
    static func removingInstallerBlock(from content: String) -> String {
        var out: [String] = []
        var inBlock = false
        for line in content.components(separatedBy: "\n") {
            if line == marker {
                inBlock = true
                if out.last == "" { out.removeLast() }
                continue
            }
            if inBlock && installerLines.contains(line) { continue }
            inBlock = false
            out.append(line)
        }
        return out.joined(separator: "\n")
    }
}
