import Foundation
import PlainviewKit

/// Copying lines, with their changes.
extension RecordListView {
    /// The most bytes Copy puts on the pasteboard.
    public static let copyLimit = 64 << 20

    /// The selected lines, with their changes. A run of rows is copied as pieces: stretches of lines next to each other
    /// in a file, as its bytes, line ends and all, and lines of new text, which changed expanded records count as,
    /// copied as they would be saved (`expandedSavedLines()`). Pieces of a run are joined with the ending of the file
    /// line before the join, `\r\n` or `\n`, or for a line without one (new text, or a last line without a break),
    /// with the ending new lines get in this file (`LineList.defaultEnding`), as a save would write them. Runs apart are
    /// joined with `\n`. Nil when that is more than `limit` bytes in all, which is found piece by piece, so a huge
    /// selection, such as Select All, is refused without measuring it all.
    public func copiedText(limit: Int = copyLimit) -> String? {
        let saved = records.isEmpty ? [:] : expandedSavedLines()
        let newEnding = lines.defaultEnding
        var runs: [[CopiedPiece]] = []
        var size = 0
        for run in selectedLines.rangeView {
            if !runs.isEmpty { size += 1 }
            let pieces = pieces(of: run, saved: saved, newEnding: newEnding)
            for (index, piece) in pieces.enumerated() {
                size += piece.size + (index < pieces.count - 1 ? piece.ending.count : 0)
                if size > limit { return nil }
            }
            runs.append(pieces)
        }
        // One buffer, decoded once: every piece is whole lines, so no character is split between pieces.
        var bytes: [UInt8] = []
        bytes.reserveCapacity(size)
        for (index, pieces) in runs.enumerated() {
            if index > 0 { bytes.append(0x0A) }
            for (number, piece) in pieces.enumerated() {
                switch piece.content {
                case .bytes(let data, let range): bytes.append(contentsOf: data[range])
                case .text(let text): bytes.append(contentsOf: text.utf8)
                }
                if number < pieces.count - 1 { bytes.append(contentsOf: piece.ending) }
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// A piece of a run of copied rows (`copiedText(limit:)`), and the line ending that follows it when more follows.
    private struct CopiedPiece {
        enum Content {
            /// Lines next to each other in a file: their bytes, from the start of the first to the end of the last.
            case bytes(Data, Range<Int>)
            /// A line of new text, or a changed expanded record's saved line.
            case text(String)
        }

        let content: Content
        let ending: Data

        var size: Int {
            switch content {
            case .bytes(_, let range): range.count
            case .text(let text): text.utf8.count
            }
        }
    }

    /// A run of lines as pieces: the stretches of the files they are read from, split around the lines of changed
    /// expanded records (`saved`), and lines of new text.
    private func pieces(of run: Range<Int>, saved: [Int: String], newEnding: Data) -> [CopiedPiece] {
        func ending(_ list: LineList, _ line: Int) -> Data {
            let ending = list.ending(ofLine: line)
            return ending.isEmpty ? newEnding : ending
        }
        func ending(of origin: LineOrigin?) -> Data {
            guard let (list, line) = origin?.place(in: lines) else { return newEnding }
            return ending(list, line)
        }
        func bytes(_ list: LineList, _ range: Range<Int>) -> CopiedPiece {
            let start = list.byteRange(ofLine: range.lowerBound).lowerBound
            let end = list.byteRange(ofLine: range.upperBound - 1).upperBound
            return CopiedPiece(content: .bytes(list.file.data, start..<end), ending: ending(list, range.upperBound - 1))
        }
        let savedLines = saved.keys.filter(run.contains).sorted()
        var result: [CopiedPiece] = []
        var line = run.lowerBound
        for segment in edits.segments(in: lines, for: run) {
            switch segment {
            case .text(let text, let origin):
                result.append(CopiedPiece(content: .text(saved[line] ?? text), ending: ending(of: origin)))
                line += 1
            case .lines(let list, let range):
                var from = range.lowerBound
                for savedLine in savedLines where savedLine >= line && savedLine < line + range.count {
                    let at = range.lowerBound + savedLine - line
                    if at > from { result.append(bytes(list, from..<at)) }
                    result.append(CopiedPiece(content: .text(saved[savedLine]!), ending: ending(list, at)))
                    from = at + 1
                }
                if from < range.upperBound { result.append(bytes(list, from..<range.upperBound)) }
                line += range.count
            }
        }
        return result
    }
}
