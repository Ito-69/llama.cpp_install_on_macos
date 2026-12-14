import Foundation

/// CPU, memory and GPU use of LlamaMate and llama-server, for the settings
/// window. The CPU use of LlamaMate is measured since the previous call.
final class UsageMonitor {
    private var lastSelfCpuTime: Double = 0
    private var lastSelfSampleTime: TimeInterval = 0

    /// One line for display. Runs `ps` and `ioreg`, so call it off the main thread.
    func summary() -> String {
        var parts = [String(format: "LlamaMate: %.1f%% CPU · %.1f MB RAM", cpuPercent(), Double(memoryBytes()) / 1_000_000.0)]
        if let server = serverUsageFromPS() {
            // ioreg "Device Utilization %" is not exposed on every GPU, so
            // label it approximate and omit it when unavailable.
            let gpuText = gpuUtilization().map { String(format: " · GPU ~%.0f%% (approx)", $0) } ?? ""
            parts.append(String(format: "llama-server: %.1f%% CPU · %.1f MB RAM%@", server.cpu, server.ramMB, gpuText))
        } else {
            parts.append("llama-server: not running")
        }
        return parts.joined(separator: "  |  ")
    }

    // MARK: This Mac

    static func systemDescription() -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let chip = chipName()
        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_000_000_000.0
        let cores = ProcessInfo.processInfo.processorCount
        return "macOS \(os) · \(chip) · \(String(format: "%.1f", ramGB)) GB RAM · \(cores) cores"
    }

    private static func chipName() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(cString: model)
    }

    // MARK: Self monitoring (Mach)

    private func memoryBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            return info.phys_footprint
        }
        return 0
    }

    private func cpuPercent() -> Double {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        let kr = task_threads(mach_task_self_, &threadList, &threadCount)
        guard kr == KERN_SUCCESS, let threads = threadList else { return 0 }
        var totalSeconds: Double = 0
        for i in 0..<Int(threadCount) {
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(THREAD_INFO_MAX)
            let kr2 = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    thread_info(threads[i], thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
                }
            }
            if kr2 == KERN_SUCCESS {
                totalSeconds += Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000.0
                totalSeconds += Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000.0
            }
        }
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)), vm_size_t(Int(threadCount) * MemoryLayout<thread_t>.stride))

        let now = Date.timeIntervalSinceReferenceDate
        let delta = now - lastSelfSampleTime
        let cpuDelta = totalSeconds - lastSelfCpuTime
        lastSelfCpuTime = totalSeconds
        lastSelfSampleTime = now

        if delta > 0 {
            return (cpuDelta / delta) * 100.0
        }
        return 0
    }

    // MARK: Server monitoring

    private func serverUsageFromPS() -> (cpu: Double, ramMB: Double)? {
        guard let output = runShell("/bin/ps", args: ["-A", "-o", "pid=,pcpu=,rss=,comm="]) else { return nil }
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.contains("llama-server") else { continue }
            let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3 else { continue }
            if let cpu = Double(parts[1]), let rss = Double(parts[2]) {
                return (cpu, rss / 1024.0)
            }
        }
        return nil
    }

    private func gpuUtilization() -> Double? {
        guard let output = runShell("/usr/sbin/ioreg", args: ["-r", "-c", "IOAccelerator"]) else { return nil }
        guard let range = output.range(of: "\"Device Utilization %\"=") else { return nil }
        let tail = output[range.upperBound...]
        let valuePart = tail.prefix(while: { $0.isNumber })
        return Double(valuePart)
    }

    private func runShell(_ path: String, args: [String]) -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        let outPipe = Pipe()
        task.standardOutput = outPipe
        task.standardError = outPipe
        do {
            try task.run()
        } catch {
            return nil
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
