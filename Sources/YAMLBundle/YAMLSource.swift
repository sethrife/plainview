import Foundation
import PlainviewKit

/// Document text as Unicode scalars, the unit libyaml counts in.
struct YAMLSource {
    let scalars: [Unicode.Scalar]
    /// The offset of each line's first scalar.
    let lineStarts: [Int]

    init(_ text: String) {
        scalars = Array(text.unicodeScalars)
        var starts = [0]
        for (index, scalar) in scalars.enumerated() where Self.isBreak(scalar) {
            if scalar == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" { continue }
            starts.append(index + 1)
        }
        lineStarts = starts
    }

    /// libyaml follows YAML 1.1, which has three more line breaks than usual.
    static func isBreak(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\n" || scalar == "\r" || scalar == "\u{85}" || scalar == "\u{2028}" || scalar == "\u{2029}"
    }

    static func isBlank(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\t" }

    func line(at offset: Int) -> Int {
        var low = 0
        var high = lineStarts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if lineStarts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }

    func column(of offset: Int) -> Int { offset - lineStarts[line(at: offset)] }

    func start(ofLine line: Int) -> Int { line < lineStarts.count ? lineStarts[line] : scalars.count }

    func isLineStart(_ offset: Int) -> Bool { offset == 0 || Self.isBreak(scalars[offset - 1]) }

    /// The first offset at or after `offset` that is not a space or tab.
    func skipBlanks(_ offset: Int) -> Int {
        var offset = offset
        while offset < scalars.count, Self.isBlank(scalars[offset]) { offset += 1 }
        return offset
    }

    func lineEnd(from offset: Int) -> Int {
        var offset = offset
        while offset < scalars.count, !Self.isBreak(scalars[offset]) { offset += 1 }
        return offset
    }

    func string(_ range: Range<Int>) -> String { String(scalars[range]) }

    /// Converts problems to diagnostics, whose ranges are UTF-16.
    func diagnostics(_ problems: [YAMLProblem]) -> [Diagnostic] {
        if problems.isEmpty { return [] }
        var offsets = [0]
        offsets.reserveCapacity(scalars.count + 1)
        for scalar in scalars { offsets.append(offsets[offsets.count - 1] + (scalar.value > 0xFFFF ? 2 : 1)) }
        return problems.map { problem in
            // Points at the last character when the text ends too early.
            let start = min(problem.range.lowerBound, max(0, scalars.count - 1))
            let end = min(max(problem.range.upperBound, start + 1), scalars.count)
            return Diagnostic(range: NSRange(location: offsets[start], length: offsets[end] - offsets[start]),
                              message: problem.message)
        }
    }
}

extension String {
    /// Collect scalars in an array and convert once. Appending to a string view piece by piece copies it every time.
    init(_ scalars: some Collection<Unicode.Scalar>) {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        self.init(view)
    }
}

/// A problem at a range of scalars.
struct YAMLProblem: Error {
    enum Kind: Equatable { case other, unknownAlias(String) }
    let range: Range<Int>
    let message: String
    var kind = Kind.other
}
