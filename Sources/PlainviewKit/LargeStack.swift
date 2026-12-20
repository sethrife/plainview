import Foundation

/// Runs recursive work on a thread with plenty of stack. Background threads normally have about 500 KB,
/// which deeply nested documents can exhaust.
public func withLargeStack<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) throws -> Value {
    let box = ResultBox<Value>()
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        box.result = Result(catching: work)
        done.signal()
    }
    thread.stackSize = 64 << 20
    thread.qualityOfService = .userInitiated
    thread.start()
    done.wait()
    return try box.result!.get()
}

/// Safe to share because the semaphore orders the one write before the one read.
private final class ResultBox<Value>: @unchecked Sendable {
    var result: Result<Value, any Error>?
}
