import AppKit
import Foundation

final class AppUpdateManager {
    static let shared = AppUpdateManager()

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    func check(completion: @escaping (String?) -> Void) {
        guard let url = URL(string: "https://api.github.com/repos/Ito-69/llama.cpp_install_on_macos/releases/latest") else {
            completion(nil)
            return
        }

        URLSession.shared.dataTask(with: url) { data, _, error in
            guard let data = data, error == nil,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tagName = json["tag_name"] as? String else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            let latestVersion = tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
            let isNewer = self.compareVersions(latestVersion, self.currentVersion) > 0

            DispatchQueue.main.async {
                completion(isNewer ? latestVersion : nil)
            }
        }.resume()
    }

    func compareVersions(_ a: String, _ b: String) -> Int {
        func parse(_ v: String) -> (nums: [Int], suffix: String) {
            let split = v.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let head = String(split[0])
            let suffix = split.count > 1 ? String(split[1]) : ""
            let nums = head.split(separator: ".").map { Int($0) ?? 0 }
            return (nums, suffix)
        }
        let pa = parse(a), pb = parse(b)
        let count = max(pa.nums.count, pb.nums.count)
        for i in 0..<count {
            let av = i < pa.nums.count ? pa.nums[i] : 0
            let bv = i < pb.nums.count ? pb.nums[i] : 0
            if av != bv { return av > bv ? 1 : -1 }
        }
        // Equal numeric version: a release (no suffix) outranks a pre-release
        // (e.g. 2.3.21 > 2.3.21-beta).
        switch (pa.suffix.isEmpty, pb.suffix.isEmpty) {
        case (true, true):   return 0
        case (true, false):  return 1
        case (false, true):  return -1
        case (false, false): return pa.suffix == pb.suffix ? 0 : (pa.suffix < pb.suffix ? -1 : 1)
        }
    }

    func isInstalledViaHomebrew() -> Bool {
        let fm = FileManager.default
        let paths = [
            "/opt/homebrew/Caskroom/llamamate",
            "/usr/local/Caskroom/llamamate"
        ]
        for path in paths {
            if fm.fileExists(atPath: path) { return true }
        }
        return Bundle.main.bundlePath.contains("Caskroom/llamamate")
    }

    func showResult() {
        let version = currentVersion
        check { latestVersion in
            if let v = latestVersion {
                MenuBarController.shared.setUpdateAvailable(true)
                let alert = NSAlert()
                alert.messageText = "Update Available"
                if self.isInstalledViaHomebrew() {
                    let command = "brew update && brew upgrade --cask llamamate"
                    alert.informativeText = "LlamaMate v\(v) is available.\n\nYou installed via Homebrew. Run this in Terminal to upgrade:\n\n\(command)"
                    alert.addButton(withTitle: "Copy Command")
                    alert.addButton(withTitle: "Cancel")
                    if alert.runModal() == .alertFirstButtonReturn {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(command, forType: .string)
                    }
                } else {
                    alert.informativeText = "LlamaMate v\(v) is available. Download from GitHub?"
                    alert.addButton(withTitle: "Download")
                    alert.addButton(withTitle: "Cancel")
                    if alert.runModal() == .alertFirstButtonReturn {
                        MenuBarController.shared.setUpdateAvailable(false)
                        guard let url = URL(string: "https://github.com/Ito-69/llama.cpp_install_on_macos/releases/latest") else { return }
                        NSWorkspace.shared.open(url)
                    }
                }
            } else {
                MenuBarController.shared.setUpdateAvailable(false)
                let alert = NSAlert()
                alert.messageText = "Up to Date"
                alert.informativeText = "LlamaMate v\(version) is the latest version."
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        }
    }
}
