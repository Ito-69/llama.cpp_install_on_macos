import Foundation
import Metal

/// Memory a model needs with a given context and KV cache type.
struct RamEstimate {
    let modelGB: Double
    let contextGB: Double
    let isApproximate: Bool
    /// The context length the model was trained for, if known.
    let modelContext: Int?

    var neededGB: Double { modelGB + contextGB }

    /// Nil if there is no model file at `modelPath`.
    init?(modelPath: String, context: Int, cacheType: String) {
        let size = (try? FileManager.default.attributesOfItem(atPath: modelPath)[.size] as? Int64) ?? 0
        guard size > 0 else { return nil }
        modelGB = Double(size) / 1_000_000_000.0

        // Precise KV-cache size from the GGUF header when we can read it.
        if let meta = GGUFInfo.read(path: modelPath), meta.isComplete,
           let kvHeads = meta.totalKVHeads, let kDim = meta.effectiveKeyLength {
            // K and V, for every KV head of every layer that keeps a KV cache
            // (hybrid models skip their recurrent layers).
            let bytes = 2.0 * Double(kvHeads) * Double(kDim) * Double(context) * Self.bytesPerElement(cacheType)
            contextGB = bytes / 1_000_000_000.0
            isApproximate = meta.isApproximate
            modelContext = meta.contextLength
        } else {
            // Fallback heuristic (~30% of model at 8k), clearly marked.
            let cacheFactor: Double = (cacheType == "q4_0") ? 0.25 : (cacheType == "q8_0" ? 0.5 : 1.0)
            contextGB = modelGB * 0.3 * (Double(context) / 8192.0) * cacheFactor
            isApproximate = true
            modelContext = nil
        }
    }

    /// Bytes per KV-cache element for a cache type.
    private static func bytesPerElement(_ type: String) -> Double {
        switch type {
        case "q4_0": return 0.5625   // 4.5 bits
        case "q8_0": return 1.0625   // 8.5 bits
        default:     return 2.0      // f16
        }
    }

    /// "Available" for a GPU-offloaded model is the Metal working-set budget
    /// (Metal only gets a fraction of RAM), falling back to 70% of physical.
    static var availableGB: Double {
        if let dev = MTLCreateSystemDefaultDevice(), dev.recommendedMaxWorkingSetSize > 0 {
            return Double(dev.recommendedMaxWorkingSetSize) / 1_000_000_000.0
        }
        return Double(ProcessInfo.processInfo.physicalMemory) * 0.70 / 1_000_000_000.0
    }
}
