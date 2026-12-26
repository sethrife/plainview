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

    @Test func aLargeStackThreadRunsWithLargeStackInline() async throws {
        let (outer, inner, size) = await onLargeStackThread { () -> (ObjectIdentifier, ObjectIdentifier, Int) in
            let outer = ObjectIdentifier(Thread.current)
            let inner = (try? withLargeStack { ObjectIdentifier(Thread.current) }) ?? outer
            return (outer, inner, Thread.current.stackSize)
        }
        #expect(outer == inner)
        #expect(size >= 64 << 20)
    }

    @Test func aLargeStackThreadHasRoomForDeepRecursion() async {
        @Sendable func depth(_ n: Int) -> Int { n == 0 ? 0 : 1 + depth(n - 1) }
        // About 100 bytes a frame or more: far past a background thread's 512 KB.
        #expect(await onLargeStackThread { depth(100_000) } == 100_000)
    }

    @Test func nestedErrorsAreThrown() throws {
        struct Oops: Error {}
        #expect(throws: Oops.self) {
            try withLargeStack { try withLargeStack { () throws -> Int in throw Oops() } }
        }
    }
}
