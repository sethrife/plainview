import AppKit
import PlainviewKit

enum TokenColors {
    /// Created once: adaptive colors are only equal to themselves.
    private static let colors = Dictionary(uniqueKeysWithValues: TokenKind.allCases.map { ($0, makeColor(for: $0)) })

    static func color(for kind: TokenKind) -> NSColor { colors[kind] ?? .textColor }

    private static func makeColor(for kind: TokenKind) -> NSColor {
        switch kind {
        case .key: pair(0x7A3E9D, 0xD2A8FF)
        case .string: pair(0xA8321F, 0xFF9E8A)
        case .number: pair(0x1F56B5, 0x8AB8FF)
        case .literal: pair(0x0B6E6E, 0x6FD6D6)
        case .escape: pair(0x8A5A00, 0xE8C060)
        case .comment: pair(0x5F6B76, 0x98A4AF)
        case .anchor, .tag: pair(0x2E6B2E, 0x8FD48F)
        }
    }

    private static func pair(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) }
    }

    private static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
