import Foundation

/// Runs recursive work on a thread with plenty of stack. Background threads normally have about 500 KB,
/// which deeply nested documents can exhaust. Work already on such a thread, such as a nested call, runs inline,
/// so wrapping a loop in one call makes the calls inside it cheap.
public func withLargeStack<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) throws -> Value {
    if Thread.current.threadDictionary[largeStackKey] != nil { return try work() }
    let box = ResultBox<Value>()
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        Thread.current.threadDictionary[largeStackKey] = true
        box.result = Result(catching: work)
        done.signal()
    }
    thread.stackSize = largeStackSize
    thread.qualityOfService = .userInitiated
    thread.start()
    done.wait()
    return try box.result!.get()
}

/// Runs `work` on a new thread with plenty of stack, without blocking the caller, for long work that would otherwise
/// start a thread for each `withLargeStack` call in it, such as Format's blocks: those run inline there.
public func onLargeStackThread<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { continuation in
        let thread = Thread {
            Thread.current.threadDictionary[largeStackKey] = true
            continuation.resume(returning: work())
        }
        thread.stackSize = largeStackSize
        thread.qualityOfService = .userInitiated
        thread.start()
    }
}

private let largeStackSize = 64 << 20
/// Marks threads started by `withLargeStack`.
private let largeStackKey = "PlainviewKit.largeStack"

/// Safe to share because the semaphore orders the one write before the one read.
private final class ResultBox<Value>: @unchecked Sendable {
    var result: Result<Value, any Error>?
}
