import Foundation

/// Maps UTF-16 offsets to zero-based line numbers. Line ranges include the line ending.
public struct LineIndex: Sendable, Equatable {
    public private(set) var starts: [Int]
    public private(set) var length: Int

    public init(_ text: String) {
        var starts = [0]
        var offset = 0
        var previousWasCR = false
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A {
                if previousWasCR { starts[starts.count - 1] = offset } else { starts.append(offset) }
            } else if unit == 0x0D || unit == 0x2028 || unit == 0x2029 || unit == 0x85 {
                starts.append(offset)
            }
            previousWasCR = unit == 0x0D
        }
        self.starts = starts
        self.length = offset
    }

    /// Updates the index after an edit, looking only at the edited characters.
    /// `editedRange` is in `text`, the new text; `delta` is the change in length.
    public mutating func update(text: NSString, editedRange: NSRange, delta: Int) {
        let start = editedRange.location
        let end = NSMaxRange(editedRange)
        let oldEnd = end - delta
        // A line start depends on the characters on both sides of it, so both edges are checked again.
        let firstStale = max(1, firstIndex(atOrAfter: max(1, start)))
        let firstKept = max(firstStale, firstIndex(atOrAfter: oldEnd + 1))
        var fresh: [Int] = []
        if end >= max(1, start) {
            for offset in max(1, start)...end where offset <= text.length {
                switch text.character(at: offset - 1) {
                case 0x0A, 0x2028, 0x2029, 0x85: fresh.append(offset)
                case 0x0D where offset == text.length || text.character(at: offset) != 0x0A: fresh.append(offset)
                default: break
                }
            }
        }
        if delta != 0 {
            for index in firstKept..<starts.count { starts[index] += delta }
        }
        starts.replaceSubrange(firstStale..<firstKept, with: fresh)
        length = text.length
    }

    private func firstIndex(atOrAfter offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] < offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    public var count: Int { starts.count }

    public func line(at offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }

    public func range(ofLine line: Int) -> NSRange {
        let end = line + 1 < starts.count ? starts[line + 1] : length
        return NSRange(location: starts[line], length: end - starts[line])
    }
}
