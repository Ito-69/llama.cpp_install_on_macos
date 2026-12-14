import AppKit
import CryptoKit
import Foundation

// MARK: - Config Manager

final class ConfigManager {
    static let shared = ConfigManager()

    private let configPath = "\(NSHomeDirectory())/.config/llama/server.conf"
    private let startScriptPath = "\(NSHomeDirectory())/.local/bin/llama-server-start.sh"
    private let startScriptHashPath = "\(NSHomeDirectory())/.config/llama/.start-script.sha256"
    let localConfigPath = "\(NSHomeDirectory())/.config/llama/server.local.conf"

    /// SHA-256 of start scripts shipped by LlamaMate (v2.4.0 …). An installed
    /// script matching one of these is an unmodified older copy and is replaced
    /// silently. Keep in sync with KNOWN_START_SCRIPT_HASHES in install-llama.sh.
    static let knownShippedStartScriptHashes: Set<String> = [
        "66488562d9ebb401d0517417c77488f239016cea5e6272ee9c66f70467257c72",
        "cdfe5ee9e1ff5335038f811d68b589030b4b55067a0ca4ebbe50a82dae32f706",
    ]

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Read

    func read() -> ServerConfig {
        ServerConfig(fileContent: (try? String(contentsOfFile: configPath, encoding: .utf8)) ?? "")
    }

    // MARK: Write server.conf

    /// Re-detects model features (MTP heads, reasoning-effort levels) for the configured model and
    /// rewrites server.conf only if the stored value is stale — e.g. after the
    /// installer switched models. Takes effect on the next server start.
    func refreshModelCapabilities() {
        let config = read()
        guard !config.modelPath.isEmpty,
              FileManager.default.fileExists(atPath: config.modelPath) else { return }
        if Self.detectMTP(modelPath: config.modelPath) != config.modelHasMTP
            || Self.detectEfforts(modelPath: config.modelPath) != config.modelEfforts {
            try? write(config)
            ServerManager.shared.reloadConfig()
        }
    }

    /// "1" when the model at `path` ships MTP heads llama.cpp can use.
    static func detectMTP(modelPath: String) -> String {
        guard !modelPath.isEmpty, let meta = GGUFInfo.read(path: modelPath) else { return "0" }
        return meta.supportsMTP ? "1" : "0"
    }

    /// Space-separated effort levels the model at `path` accepts ("" = any).
    static func detectEfforts(modelPath: String) -> String {
        guard !modelPath.isEmpty, let meta = GGUFInfo.read(path: modelPath) else { return "" }
        return meta.reasoningEfforts.joined(separator: " ")
    }

    func write(_ config: ServerConfig) throws {
        var config = config
        config.modelHasMTP = Self.detectMTP(modelPath: config.modelPath)
        config.modelEfforts = Self.detectEfforts(modelPath: config.modelPath)
        let current = (try? String(contentsOfFile: configPath, encoding: .utf8)) ?? ""
        try FileManager.default.createDirectory(atPath: (configPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try config.fileContent(replacing: current).write(toFile: configPath, atomically: true, encoding: .utf8)
        // server.conf may hold an API key — keep it owner-only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configPath)
        if let backup = try writeStartScript() {
            notifyStartScriptBackup(backup)
        }
    }

    // MARK: Apply changes (write + reload + restart)

    func apply(_ config: ServerConfig, forceRestart: Bool = false) throws {
        // Restarting clears llama-server's prompt cache (a long agent prompt can
        // take a minute to process again), so only restart when something
        // actually changed — or when the server is not running.
        let changed = config != read()
        try write(config)
        if changed || forceRestart || ServerManager.shared.state == .stopped {
            ServerManager.shared.reloadConfigAndRestart()
        }
    }

    // MARK: Start script

    /// Installs the start script by copying the canonical
    /// `llama-server-start.sh` bundled in the app's Resources. The script is a
    /// single source of truth shared with `install-llama.sh`; it reads all of
    /// its parameters from `server.conf` at launch, so it does not need to be
    /// regenerated when settings change — only (re)installed.
    /// Returns the path of a backup if the installed script had been edited by
    /// hand (it is saved as llama-server-start.sh.user-<timestamp> first).
    @discardableResult
    func writeStartScript() throws -> String? {
        try FileManager.default.createDirectory(atPath: (startScriptPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)

        guard let resPath = Bundle.main.resourcePath else {
            throw NSError(domain: "LlamaMate", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Could not locate app resources."])
        }
        let bundled = resPath + "/llama-server-start.sh"
        guard FileManager.default.fileExists(atPath: bundled) else {
            throw NSError(domain: "LlamaMate", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Bundled llama-server-start.sh is missing from the app."])
        }

        // Atomic install: stage into a temp file in the same directory, make it
        // executable, then swap it into place — there is never a window where
        // the start script is missing or half-written.
        let fm = FileManager.default

        // Keep hand edits: back up an installed script that is neither the new
        // one, nor a known shipped version, nor the last one we installed.
        var backupPath: String?
        if let current = fm.contents(atPath: startScriptPath),
           let incoming = fm.contents(atPath: bundled),
           current != incoming {
            let currentHash = Self.sha256Hex(current)
            let lastInstalled = (try? String(contentsOfFile: startScriptHashPath, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if currentHash != lastInstalled && !Self.knownShippedStartScriptHashes.contains(currentHash) {
                let fmt = DateFormatter()
                fmt.dateFormat = "yyyyMMdd-HHmmss"
                fmt.locale = Locale(identifier: "en_US_POSIX")
                let bak = startScriptPath + ".user-" + fmt.string(from: Date())
                if (try? fm.copyItem(atPath: startScriptPath, toPath: bak)) != nil {
                    backupPath = bak
                }
            }
        }

        let tmpPath = startScriptPath + ".new-\(ProcessInfo.processInfo.processIdentifier)"
        if fm.fileExists(atPath: tmpPath) { try fm.removeItem(atPath: tmpPath) }
        try fm.copyItem(atPath: bundled, toPath: tmpPath)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmpPath)

        if fm.fileExists(atPath: startScriptPath) {
            _ = try fm.replaceItemAt(URL(fileURLWithPath: startScriptPath),
                                     withItemAt: URL(fileURLWithPath: tmpPath))
        } else {
            try fm.moveItem(atPath: tmpPath, toPath: startScriptPath)
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: startScriptPath)

        if let installed = fm.contents(atPath: startScriptPath) {
            try? fm.createDirectory(atPath: (startScriptHashPath as NSString).deletingLastPathComponent,
                                    withIntermediateDirectories: true)
            try? (Self.sha256Hex(installed) + "\n").write(toFile: startScriptHashPath, atomically: true, encoding: .utf8)
        }
        writeLocalConfigTemplateIfMissing()
        return backupPath
    }

    // MARK: server.local.conf — EXTRA_ARGS

    /// EXTRA_ARGS from server.local.conf ("" if not set). Like bash, the last
    /// assignment wins; commented lines are ignored.
    func readExtraArgs() -> String {
        guard let content = try? String(contentsOfFile: localConfigPath, encoding: .utf8) else { return "" }
        var value = ""
        for line in content.components(separatedBy: .newlines) {
            guard let rhs = Self.extraArgsAssignment(line) else { continue }
            value = ShellQuoting.unquote(rhs)
        }
        return value
    }

    /// The right-hand side of an `EXTRA_ARGS=` / `export EXTRA_ARGS=` line.
    private static func extraArgsAssignment(_ line: String) -> String? {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") { return nil }
        if t.hasPrefix("export ") { t = String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        guard t.hasPrefix("EXTRA_ARGS=") else { return nil }
        return String(t.dropFirst("EXTRA_ARGS=".count))
    }

    /// Sets EXTRA_ARGS in server.local.conf and leaves every other line as the
    /// user wrote it. An empty value removes the assignment. Returns true if
    /// the effective value changed.
    @discardableResult
    func writeExtraArgs(_ raw: String) throws -> Bool {
        let value = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard value != readExtraArgs() else { return false }

        writeLocalConfigTemplateIfMissing()
        let content = (try? String(contentsOfFile: localConfigPath, encoding: .utf8)) ?? ""
        var lines = content.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }

        let assignment = "EXTRA_ARGS=\"\(ShellQuoting.escape(value))\""
        var replaced = false
        lines = lines.compactMap { line in
            guard Self.extraArgsAssignment(line) != nil else { return line }
            if replaced { return nil }            // drop duplicates
            replaced = true
            return value.isEmpty ? nil : assignment
        }
        if !replaced && !value.isEmpty {
            lines.append(assignment)
        }

        try FileManager.default.createDirectory(atPath: (localConfigPath as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(toFile: localConfigPath, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: localConfigPath)
        return true
    }

    /// Creates a commented server.local.conf once. Never touches an existing one.
    func writeLocalConfigTemplateIfMissing() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: localConfigPath) else { return }
        let template = """
        # server.local.conf — your own llama-server settings.
        # LlamaMate never writes or overwrites this file, so it survives updates.
        # It is read after server.conf, before the server starts.
        #
        # Extra llama-server flags (space-separated; values with spaces not supported):
        # EXTRA_ARGS="-np 1"
        #
        # Many llama-server options can also be set as environment variables
        # (used only when LlamaMate does not pass that flag itself):
        # export LLAMA_ARG_N_PARALLEL=1

        """
        try? fm.createDirectory(atPath: (localConfigPath as NSString).deletingLastPathComponent,
                                withIntermediateDirectories: true)
        if (try? template.write(toFile: localConfigPath, atomically: true, encoding: .utf8)) != nil {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: localConfigPath)
        }
    }

    // MARK: Paths (read-only access)

    var configFilePath: String { configPath }
    var startScriptFilePath: String { startScriptPath }
}
