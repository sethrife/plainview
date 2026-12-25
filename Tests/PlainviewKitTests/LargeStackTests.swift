import Foundation
import Testing
@testable import PlainviewKit

struct LargeStackTests {
    @Test func workRunsOnALargeStack() throws {
        let size = try withLargeStack { Thread.current.stackSize }
        #expect(size >= 64 << 20)
    }

    @Test func nestedCallsRunInline() throws {
        let same = try withLargeStack {
            let outer = ObjectIdentifier(Thread.current)
            let inner = try withLargeStack { ObjectIdentifier(Thread.current) }
            return outer == inner
        }
        #expect(same)
    }

    @Test func nestedErrorsAreThrown() throws {
        struct Oops: Error {}
        #expect(throws: Oops.self) {
            try withLargeStack { try withLargeStack { () throws -> Int in throw Oops() } }
        }
    }
}
