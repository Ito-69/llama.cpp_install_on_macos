import AppKit
import Foundation

enum ServerState {
    case stopped   // nothing listening on the port
    case loading   // reachable but still loading the model (HTTP 503)
    case running   // ready (HTTP 200)
}

final class ServerManager {
    static let shared = ServerManager()

    private let launchAgentPlist = "\(NSHomeDirectory())/Library/LaunchAgents/com.llama.cpp.server.plist"
    private let launchAgentService = "gui/\(getuid())/com.llama.cpp.server"
    private let workQueue = DispatchQueue(label: "com.llamamate.server.control")
    private let healthSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2
        cfg.timeoutIntervalForResource = 2
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    private(set) var state: ServerState = .stopped
    private(set) var portBusy = false
    var isRunning: Bool { state == .running }
    private(set) var apiKey = ""
    private(set) var modelLabel = ""
    private(set) var modelRepo = ""
    private(set) var modelFile = ""
    private(set) var modelPath = ""
    private(set) var port = "8080"
    private(set) var host = "0.0.0.0"
    private(set) var context = "8192"
    private(set) var ngl = "99"
    private(set) var fa = "1"
    private(set) var ctk = "q8_0"
    private(set) var ctv = "q8_0"
    private(set) var threads = "0"
    private(set) var batchSize = "2048"
    private(set) var ubatchSize = "512"
    private(set) var cacheReuse = "256"
    private(set) var mlock = "0"
    private(set) var threadsBatch = ""
    private(set) var reasoningEffort = "default"
    private(set) var reasoningBudget = ""
    private(set) var mtp = "auto"
    private(set) var mtpDraft = "4"
    private(set) var modelHasMTP = "0"
    private(set) var parallel = ""
    private(set) var profile = "balanced"

    var onStatusChange: (() -> Void)?

    var webUIURL: String { "http://127.0.0.1:\(port)" }

    init() {
        loadConfig()
    }

    static func isAppleSilicon() -> Bool {
        var hw: Int = 0
        var size = MemoryLayout<Int>.size
        sysctlbyname("hw.optional.arm64", &hw, &size, nil, 0)
        return hw != 0
    }

    func applyProfile(_ profile: String) {
        self.profile = profile
        let isAS = ServerManager.isAppleSilicon()
        switch profile {
        case "fast":
            ngl = isAS ? "99" : "1"
            fa = isAS ? "1" : "0"
            ctk = isAS ? "q8_0" : "f16"
            ctv = isAS ? "q8_0" : "f16"
            batchSize = "2048"
            ubatchSize = "512"
        case "balanced":
            ngl = isAS ? "99" : "0"
            fa = isAS ? "1" : "0"
            ctk = isAS ? "q8_0" : "f16"
            ctv = isAS ? "q8_0" : "f16"
            batchSize = "2048"
            ubatchSize = "512"
        case "accurate":
            ngl = isAS ? "99" : "0"
            fa = "0"
            ctk = "f16"
            ctv = "f16"
            batchSize = "2048"
            ubatchSize = "512"
        default:
            break
        }
        if isAS {
            var pcores: Int32 = 0
            var size = MemoryLayout<Int32>.size
            sysctlbyname("hw.perflevel0.logicalcpu", &pcores, &size, nil, 0)
            if pcores > 0 { threads = String(pcores) }
        }
    }

    static func perfLevelCores() -> Int {
        var pcores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("hw.perflevel0.logicalcpu", &pcores, &size, nil, 0)
        return Int(pcores)
    }

    private func loadConfig() {
        let config = ConfigManager.shared.read()
        modelLabel = config.modelLabel
        modelRepo = config.modelRepo
        modelFile = config.modelFile
        modelPath = config.modelPath
        port = config.port
        context = config.context
        host = config.host
        ngl = config.ngl
        fa = config.fa
        ctk = config.ctk
        ctv = config.ctv
        threads = config.threads
        batchSize = config.batchSize
        ubatchSize = config.ubatchSize.isEmpty ? "512" : config.ubatchSize
        cacheReuse = config.cacheReuse
        mlock = config.mlock
        threadsBatch = config.threadsBatch
        reasoningEffort = config.reasoningEffort.isEmpty ? "default" : config.reasoningEffort
        reasoningBudget = config.reasoningBudget
        mtp = config.mtp.isEmpty ? "auto" : config.mtp
        mtpDraft = config.mtpDraft.isEmpty ? "4" : config.mtpDraft
        modelHasMTP = config.modelHasMTP
        parallel = config.parallel
        profile = config.profile
        apiKey = config.apiKey
    }

    /// Polls the server's /health endpoint off the main thread and reports the
    /// resulting state. /health is unauthenticated in llama.cpp, so this works
    /// regardless of whether an API key is configured. onStatusChange fires on
    /// the main thread only when the state actually changes.
    func checkStatus() {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return }
        let task = healthSession.dataTask(with: url) { [weak self] _, response, _ in
            guard let self = self else { return }
            // Classify off-main, then mutate/read all shared state on main only.
            let newState: ServerState
            let busy: Bool
            if let http = response as? HTTPURLResponse {
                switch http.statusCode {
                case 200: newState = .running; busy = false
                case 503: newState = .loading; busy = false
                default:  newState = .stopped; busy = true   // some other app answers on this port
                }
            } else {
                newState = .stopped; busy = false
            }
            DispatchQueue.main.async {
                let changed = (newState != self.state) || (busy != self.portBusy)
                self.state = newState
                self.portBusy = busy
                if changed { self.onStatusChange?() }
            }
        }
        task.resume()
    }

    /// `brew upgrade` runs the old cask's `uninstall launchctl:` directive,
    /// which unloads the agent AND deletes its plist. Recreate the plist (same
    /// content as `write_launch_agent_files` in install-llama.sh) whenever
    /// llama.cpp is installed but the plist is missing. Only writes the file —
    /// it never loads or starts the server. Returns true if the plist exists.
    @discardableResult
    func ensureLaunchAgentPlist() -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: launchAgentPlist) { return true }

        let home = NSHomeDirectory()
        let startScript = home + "/.local/bin/llama-server-start.sh"
        guard fm.isExecutableFile(atPath: home + "/.local/bin/llama-server"),
              fm.fileExists(atPath: CONFIG_PATH) else { return false }
        if !fm.fileExists(atPath: startScript) {
            try? ConfigManager.shared.writeStartScript()
        }

        let plist: [String: Any] = [
            "Label": "com.llama.cpp.server",
            "ProgramArguments": [startScript],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ThrottleInterval": 10,
            "StandardOutPath": home + "/Library/Logs/llama-server.log",
            "StandardErrorPath": home + "/Library/Logs/llama-server.err.log",
            "EnvironmentVariables": [
                "PATH": home + "/.local/bin:/usr/local/bin:/usr/bin:/bin",
                "DYLD_LIBRARY_PATH": home + "/.local/lib",
            ],
        ]
        do {
            try fm.createDirectory(atPath: (launchAgentPlist as NSString).deletingLastPathComponent,
                                   withIntermediateDirectories: true)
            try fm.createDirectory(atPath: home + "/Library/Logs", withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: URL(fileURLWithPath: launchAgentPlist), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private var isAgentLoaded: Bool {
        launchctl("print", launchAgentService).status == 0
    }

    func startServer() {
        workQueue.async {
            guard self.ensureLaunchAgentPlist() else {
                self.reportError("Could not start the server",
                                 "llama.cpp is not installed, or the LaunchAgent could not be created at:\n\(self.launchAgentPlist)\n\nUse Check for llama.cpp Update… or reinstall llama.cpp.")
                return
            }
            if self.isAgentLoaded {
                // Already loaded (e.g. KeepAlive gave up): just (re)start it.
                self.launchctl("enable", self.launchAgentService)
                self.launchctl("kickstart", self.launchAgentService)
            } else {
                self.launchctl("enable", self.launchAgentService)
                // RunAtLoad starts the server as soon as the agent is loaded.
                let r = self.launchctl("bootstrap", "gui/\(getuid())", self.launchAgentPlist)
                if r.status != 0 {
                    self.reportError("Could not start the server",
                                     "launchctl bootstrap failed (exit \(r.status)).\n\n\(r.output)\n\nSee View Server Logs… for details.")
                }
            }
        }
    }

    func stopServer() {
        workQueue.async {
            self.launchctl("bootout", self.launchAgentService)
        }
    }

    func restartServer() {
        workQueue.async {
            // A stopped server has no loaded agent, so kickstart would fail
            // silently — start it properly instead.
            if self.isAgentLoaded {
                self.launchctl("kickstart", "-k", self.launchAgentService)
            } else {
                self.startServer()
            }
        }
    }

    /// Re-reads server.conf without touching the running server.
    func reloadConfig() {
        loadConfig()
    }

    func reloadConfigAndRestart() {
        loadConfig()
        restartServer()
    }

    /// Runs launchctl and returns its exit status and combined output.
    @discardableResult
    private func launchctl(_ args: String...) -> (status: Int32, output: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = args
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let out = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (task.terminationStatus, out)
    }

    /// Shows an error alert on the main thread (callers may be on workQueue).
    private func reportError(_ title: String, _ message: String) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}
