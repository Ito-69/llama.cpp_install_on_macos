// Tests built together with every app source except main.swift.
// Usage: app-test REPO_ROOT GGUF_FIXTURES
import Foundation

var failures = 0
func check(_ name: String, _ got: String, _ want: String) {
    if got == want { print("ok    \(name)") } else { print("FAIL  \(name)\n      got:  \(got)\n      want: \(want)"); failures += 1 }
}
let root = CommandLine.arguments[1], fixtures = CommandLine.arguments[2]

// Version line of llama-server, old and new format.
func build(_ s: String) -> String { ModelRequirements.parseBuild(s).map(String.init) ?? "nil" }
check("build: new format", build("version: 1.1.1-dev (build 13269, commit 467be7e23)\nbuilt with AppleClang"), "13269")
check("build: old format", build("version: 12182 (abc1234)"), "12182")
check("build: unknown", build("dyld: Library not loaded") + build("version: 0 (unknown)"), "nilnil")

// Helper files are not models.
let names = ["mmproj-F16.gguf", "gemma-mmproj-f16.gguf", "MTP/mtp-Qwen4-Q4_K.gguf", "MTP/dflash-Qwen4-Q8_0.gguf",
             "Qwen3.6-27B-MTP-Q4_K_M.gguf", "Qwen4-35B-A3B-UD-Q2_K_XL-00001-of-00002.gguf"]
check("helper files", names.filter(ModelManager.isHelperFile).joined(separator: " "), names.prefix(4).joined(separator: " "))

// The catalog entry that depends on memory, from the real catalog file.
struct File: Decodable { let models: [CuratedModel]; let byMemory: [MemoryPickedModel] }
let catalog = try! JSONDecoder().decode(File.self, from: Data(contentsOf: URL(fileURLWithPath: root + "/catalog/models.json")))
func qwen4(_ gb: Double) -> String {
    let list = CuratedModel.merge(catalog.models, catalog.byMemory, macGB: gb)
    let sorted = zip(list, list.dropFirst()).allSatisfy { $0.minRAM <= $1.minRAM }
    let m = list.first { $0.id.contains("Qwen4") }
    return "\(m?.file?.components(separatedBy: "/")[0] ?? "none") \(list.count - catalog.models.count) \(sorted)"
}
check("Qwen 4 on 16 GB", qwen4(16), "none 0 true")
check("Qwen 4 on 24 GB", qwen4(24), "UD-Q2_K_XL 1 true")
check("Qwen 4 on 32 GB", qwen4(32), "UD-IQ4_XS 1 true")
check("Qwen 4 on 36 GB", qwen4(36), "UD-IQ4_XS 1 true")
check("Qwen 4 on 48 GB", qwen4(48), "UD-Q4_K_XL 1 true")
check("Qwen 4 on 128 GB", qwen4(128), "UD-Q6_K 1 true")

// Memory estimate of a split model with a table on disk.
let q4 = fixtures + "/q4-00001-of-00002.gguf"
func estimate(_ context: Int) -> String {
    let e = RamEstimate(modelPath: q4, context: context, cacheType: "q8_0")!
    return String(format: "%.1f %.2f %.1f", e.modelGB, e.contextGB, e.onDiskGB)
}
check("estimate: 8k", estimate(8192), "16.0 0.10 11.0")
check("estimate: 128k", estimate(131072), "16.0 1.57 11.0")
func roomier(_ context: Int, _ gb: Double, _ path: String = q4) -> String {
    RamEstimate.roomierContext(than: context, options: [8192, 32768, 65536, 131072, 262144], modelPath: path,
                               cacheType: "q8_0", availableGB: gb).map(String.init) ?? "none"
}
check("hint: lots of memory", roomier(8192, 48), "262144")
check("hint: little memory", roomier(8192, 21), "65536")
check("hint: no memory", roomier(8192, 19), "none")
check("hint: already at the largest", roomier(262144, 48), "none")
check("hint: not above the trained context", roomier(65536, 48, fixtures + "/dense.gguf"), "131072")

if failures > 0 { exit(1) }
print("all app checks passed")
