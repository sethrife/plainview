/// A digest of a document's lines as text, without their endings: how many there are, and a 64-bit hash over each
/// line's bytes and length, in order. The same lines always give the same digest, whatever files they are read from;
/// other lines almost certainly give another. Small, so it can be kept, as by undo, in place of the lines themselves.
public struct LineDigest: Sendable, Equatable {
    public private(set) var count = 0
    public private(set) var hash: UInt64 = 0xCBF2_9CE4_8422_2325

    public init() {}

    /// Adds the next line.
    public mutating func add(_ bytes: UnsafeRawBufferPointer) {
        var hash = self.hash
        let length = bytes.count
        var index = 0
        // Eight bytes at a time, then what is left as one word, then the length, which keeps lines apart.
        while index + 8 <= length {
            hash = Self.mix(hash, bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self))
            index += 8
        }
        if index < length {
            var word: UInt64 = 0
            for (shift, offset) in (index..<length).enumerated() { word |= UInt64(bytes[offset]) << (8 * UInt64(shift)) }
            hash = Self.mix(hash, word)
        }
        self.hash = Self.mix(hash, UInt64(length) ^ 0xFF00_0000_0000_0000)
        count += 1
    }

    public mutating func add(_ text: String) {
        var text = text
        text.withUTF8 { add(UnsafeRawBufferPointer($0)) }
    }

    private static func mix(_ hash: UInt64, _ word: UInt64) -> UInt64 {
        var hash = (hash ^ word) &* 0x9E37_79B9_7F4A_7C15
        hash ^= hash >> 29
        return hash
    }
}
