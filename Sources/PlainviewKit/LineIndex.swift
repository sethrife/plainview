import Foundation

/// Maps UTF-16 offsets to zero-based line numbers. Line ranges include the line ending.
public struct LineIndex: Sendable, Equatable {
    public let starts: [Int]
    public let length: Int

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
