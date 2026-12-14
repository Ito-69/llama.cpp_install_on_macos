import Foundation

@discardableResult
func runProcess(executable: String, arguments: [String], currentDirectory: String? = nil, withHFToken: Bool = true, outputCallback: ((String) -> Void)? = nil) -> (exitCode: Int32, fullOutput: String) {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = arguments
    var env = ProcessInfo.processInfo.environment
    env["DYLD_LIBRARY_PATH"] = NSHomeDirectory() + "/.local/lib"
    if withHFToken, let hfToken = HFToken.value {
        env["HF_TOKEN"] = hfToken
    }
    task.environment = env
    let outPipe = Pipe()
    let errPipe = Pipe()
    task.standardOutput = outPipe
    task.standardError = errPipe
    if let dir = currentDirectory {
        task.currentDirectoryURL = URL(fileURLWithPath: dir)
    }

    do {
        try task.run()
    } catch {
        return (-1, "Failed to start: \(error.localizedDescription)")
    }

    let outHandle = outPipe.fileHandleForReading
    let errHandle = errPipe.fileHandleForReading
    var fullOutput = ""
    let lock = NSLock()

    // Per-stream byte buffers so a multi-byte UTF-8 character split across two
    // reads isn't turned into garbage; we only emit the complete prefix and
    // hold the incomplete tail for the next chunk.
    var outBuf = Data(), errBuf = Data()

    func decodeReady(_ buf: inout Data) -> String {
        guard !buf.isEmpty else { return "" }
        let maxDrop = min(3, buf.count) // a UTF-8 sequence is at most 4 bytes
        for drop in 0...maxDrop {
            let take = buf.count - drop
            if let s = String(data: buf.prefix(take), encoding: .utf8) {
                buf.removeFirst(take)
                return s // valid prefix; any 1–3 byte incomplete tail is kept
            }
        }
        // Dropping up to 3 bytes still fails → the bad byte is in the middle,
        // not an incomplete tail. Decode lossily and clear so output never
        // stalls and the buffer can't grow until the process exits.
        let s = String(decoding: buf, as: UTF8.self)
        buf.removeAll(keepingCapacity: true)
        return s
    }

    func pump(_ handle: FileHandle, _ buf: inout Data) {
        let data = handle.availableData
        guard !data.isEmpty else { return }
        lock.lock()
        buf.append(data)
        let s = decodeReady(&buf)
        if !s.isEmpty { fullOutput += s }
        lock.unlock()
        if !s.isEmpty { outputCallback?(s) }
    }

    outHandle.readabilityHandler = { h in pump(h, &outBuf) }
    errHandle.readabilityHandler = { h in pump(h, &errBuf) }

    task.waitUntilExit()
    outHandle.readabilityHandler = nil
    errHandle.readabilityHandler = nil

    // Drain whatever is left and flush any trailing bytes (lossily, in case the
    // stream genuinely ended mid-sequence).
    outBuf.append(outHandle.readDataToEndOfFile())
    errBuf.append(errHandle.readDataToEndOfFile())
    for buf in [outBuf, errBuf] where !buf.isEmpty {
        let rest = String(decoding: buf, as: UTF8.self)
        if !rest.isEmpty { lock.lock(); fullOutput += rest; lock.unlock(); outputCallback?(rest) }
    }

    return (task.terminationStatus, fullOutput)
}
