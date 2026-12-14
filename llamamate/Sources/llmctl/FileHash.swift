import CryptoKit
import Foundation

enum FileHash {
    /// SHA-256 of a file as lowercase hex, read in 8 MB chunks. Returns nil when
    /// the file can't be read or `isCancelled` turns true.
    static func sha256(path: String, isCancelled: () -> Bool = { false }) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if isCancelled() { return nil }
            let more: Bool? = autoreleasepool {
                do {
                    guard let chunk = try handle.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty else { return false }
                    hasher.update(data: chunk)
                    return true
                } catch { return nil }
            }
            guard let more = more else { return nil }
            if !more { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
