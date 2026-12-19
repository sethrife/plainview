import PlainviewKit

/// Finds matching brackets outside double-quoted strings.
/// Prototype only: Tree-sitter replaces this in the JSON bundle milestone.
public enum BracketScanner {
    public static func ranges(in text: String) -> [FoldRange] {
        var result: [FoldRange] = []
        var open: [(unit: UInt16, offset: Int)] = []
        var inString = false
        var escaped = false
        var offset = 0
        for unit in text.utf16 {
            defer { offset += 1 }
            if inString {
                if escaped { escaped = false }
                else if unit == 0x5C { escaped = true }
                else if unit == 0x22 || unit == 0x0A { inString = false }
                continue
            }
            switch unit {
            case 0x22: inString = true
            case 0x7B, 0x5B: open.append((unit, offset))
            case 0x7D, 0x5D:
                // `{` and `}`, and `[` and `]`, are two apart.
                if let last = open.last, last.unit + 2 == unit {
                    open.removeLast()
                    result.append(FoldRange(start: last.offset, end: offset + 1))
                }
            default: break
            }
        }
        return result
    }
}
