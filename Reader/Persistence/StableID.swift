import CryptoKit
import Foundation

enum StableID {
    static func uuid(_ parts: String...) -> UUID {
        let material = parts.joined(separator: "\u{1e}")
        let hash = SHA256.hash(data: Data(material.utf8))
        var bytes = Array(hash.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    static func monogram(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let character = trimmed.first else { return "订" }
        return String(character)
    }

    static func mutedColor(from string: String) -> (Double, Double, Double) {
        let palette: [(Double, Double, Double)] = [
            (0.72, 0.38, 0.28),
            (0.18, 0.44, 0.47),
            (0.24, 0.32, 0.48),
            (0.40, 0.45, 0.28),
            (0.52, 0.28, 0.30),
            (0.30, 0.33, 0.38),
            (0.22, 0.40, 0.36),
            (0.48, 0.33, 0.20),
            (0.28, 0.28, 0.46),
            (0.46, 0.24, 0.36),
            (0.18, 0.36, 0.48),
            (0.36, 0.30, 0.22)
        ]
        let hash = SHA256.hash(data: Data(string.utf8))
        let index = Int(Array(hash)[0]) % palette.count
        return palette[index]
    }
}
