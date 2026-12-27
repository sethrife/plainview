import Foundation
import PlainviewKit

/// Finds CSV rows in UTF-8 bytes by the same rules as `CSVParser.nextRowStart(_:from:end:unclosed:unclosedReachedEnd:)`.
///
/// The quote, CR and LF are single bytes. The separator is one UTF-16 unit, 1 to 3 bytes in UTF-8, matched as a whole.
/// The quoted-field limits count UTF-16 units, as the parser does: a byte that isn't a continuation byte is one unit,
/// and a 4-byte lead byte is two.
struct CSVRowScanner: RowScanner {
    /// The separator's UTF-8 bytes: 1 to 3 of them.
    let separator: [UInt8]

    init(separator: Character) {
        self.separator = Array(String(separator).utf8)
    }

    func scanRows(in bytes: UnsafeRawBufferPointer, from start: Int, until stop: Int) -> RowScan {
        var scan = RowScan(start: start)
        let end = bytes.count
        guard start < end, let base = bytes.baseAddress else { return scan }
        let b = base.assumingMemoryBound(to: UInt8.self)
        var rowStart = start
        var row = 0
        while rowStart < end {
            let (next, extra, ending) = nextRow(b, from: rowStart, end: end, readsPast: &scan.readsPastEnds)
            if extra > 0 { scan.spans.append(RowSpan(row: row, extraLines: extra)) }
            guard let ending else {   // the last row, without a line break
                scan.end = end
                return scan
            }
            scan.endings.insert(ending)
            scan.starts.append(UInt32(next))
            scan.end = next
            rowStart = next
            row += 1
            if next >= stop { break }
        }
        return scan
    }

    /// Where the row starting at `start` ends: the next row's start, the line breaks inside the row, and the kind of
    /// line break that ended it, or nil when it ran to `end`. Sets `readsPast` for a quote never closed, whose row's end
    /// depends on the bytes after it.
    private func nextRow(_ b: UnsafePointer<UInt8>, from start: Int, end: Int,
                         readsPast: inout Bool) -> (Int, Int, LineEndings?) {
        let first = separator[0]
        let width = separator.count
        var i = start
        var extra = 0
        while true {
            if i < end, b[i] == 0x22 {
                let open = i
                var j = i + 1
                var breaks = 0
                // UTF-16 units read after the opening quote, `j - open - 1` in the parser, which reads while
                // `j - open <= quotedLengthLimit`.
                var units = 0
                var closed = false
                while j < end, units < CSVParser.quotedLengthLimit {
                    let byte = b[j]
                    if byte == 0x22 {
                        if j + 1 < end, b[j + 1] == 0x22 { j += 2; units += 2; continue }
                        closed = true
                        j += 1
                        break
                    }
                    if byte == 0x0A || byte == 0x0D {
                        breaks += 1
                        if breaks > CSVParser.quotedLineLimit { break }
                        if byte == 0x0D, j + 1 < end, b[j + 1] == 0x0A { j += 2; units += 2; continue }
                    }
                    if byte & 0xC0 != 0x80 { units += byte >= 0xF0 ? 2 : 1 }
                    j += 1
                }
                guard closed else {
                    // Unclosed: the row ends at the first line break after the quote.
                    readsPast = true
                    var k = open + 1
                    while k < end, b[k] != 0x0A, b[k] != 0x0D { k += 1 }
                    return finish(b, at: k, end: end, extra: extra)
                }
                extra += breaks
                i = j
            }
            // An unquoted field, or what follows a closing quote, up to a separator or a line break.
            var atSeparator = false
            while i < end {
                let byte = b[i]
                if byte == 0x0A || byte == 0x0D { break }
                if byte == first, width == 1 || isSeparator(b, at: i, end: end) {
                    atSeparator = true
                    break
                }
                i += 1
            }
            if atSeparator {
                i += width
                continue
            }
            return finish(b, at: i, end: end, extra: extra)
        }
    }

    private func finish(_ b: UnsafePointer<UInt8>, at index: Int, end: Int, extra: Int) -> (Int, Int, LineEndings?) {
        guard index < end else { return (end, extra, nil) }
        if b[index] == 0x0D {
            if index + 1 < end, b[index + 1] == 0x0A { return (index + 2, extra, .crlf) }
            return (index + 1, extra, .cr)
        }
        return (index + 1, extra, .lf)
    }

    private func isSeparator(_ b: UnsafePointer<UInt8>, at index: Int, end: Int) -> Bool {
        guard index + separator.count <= end, b[index] == separator[0] else { return false }
        for k in 1..<separator.count where b[index + k] != separator[k] { return false }
        return true
    }
}
