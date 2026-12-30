import Foundation

/// Counts isolated learning evidence locally. No server request, model load or
/// executable tokenizer code. Only read the two supported Splash vocabularies.
final class LearningTokens {
    private let split: NSRegularExpression
    private let ranks: [String: Int]
    private let normalize: Bool
    private var cache = [String: Int]()
    private static let symbols: [String] = {
        var next = 256
        return (0...255).map { byte in
            if (33...126).contains(byte) || (161...172).contains(byte) || (174...255).contains(byte) {
                return String(UnicodeScalar(byte)!)
            }
            defer { next += 1 }
            return String(UnicodeScalar(next)!)
        }
    }()

    init?(model: String) {
        let folder: String
        switch model {
        case LLMProfile.splash4: folder = model
        case LLMProfile.splash38: folder = "Qwen3.8-27B-U-MLX-8bit-splash"
        default: return nil
        }
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".omlx/models").appendingPathComponent(folder).appendingPathComponent("tokenizer.json")
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bpe = json["model"] as? [String: Any], bpe["type"] as? String == "BPE",
              let merges = bpe["merges"] as? [[String]],
              let pre = json["pre_tokenizer"] as? [String: Any],
              let parts = pre["pretokenizers"] as? [[String: Any]],
              let pattern = parts.first?["pattern"] as? [String: String], let expression = pattern["Regex"],
              parts.last?["type"] as? String == "ByteLevel",
              let regex = try? NSRegularExpression(pattern: expression) else { return nil }
        normalize = (json["normalizer"] as? [String: Any])?["type"] as? String == "NFC"
        split = regex
        var table = [String: Int](minimumCapacity: merges.count)
        for (index, pair) in merges.enumerated() where pair.count == 2 {
            table[pair[0] + " " + pair[1]] = index
        }
        ranks = table
    }

    func count(_ input: String) -> Int {
        let text = normalize ? input.precomposedStringWithCanonicalMapping : input
        let ns = text as NSString
        var total = 0
        for match in split.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let piece = ns.substring(with: match.range)
            if let n = cache[piece] { total += n; continue }
            var tokens = piece.utf8.map { Self.symbols[Int($0)] }
            while tokens.count > 1 {
                var lowest = Int.max, position = 0
                for i in 1..<tokens.count {
                    if let rank = ranks[tokens[i-1] + " " + tokens[i]], rank < lowest {
                        lowest = rank
                        position = i
                    }
                }
                if lowest == Int.max { break }
                let suffix = tokens.remove(at: position)
                tokens[position-1] += suffix
            }
            cache[piece] = tokens.count
            total += tokens.count
        }
        return total
    }
}
