import AppKit
import Foundation
import Testing
import PlainviewEditor
import PlainviewKit
@testable import PlainviewApp

extension AppTests {
    /// Edits, expands and undo made while a large file saves must not wait for the save: AppKit holds the main thread for any undo step it sees registered during a save that is not cancellable.
    @MainActor @Suite(.serialized) final class SaveFreezeTests {
        nonisolated static func spin(_ t: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(t)) }

        static func seconds(_ d: Duration) -> Double {
            Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        }

        func probe(name: String, contents: String, edit: (DocumentWindowController) -> Void,
                   editDuringSave: (DocumentWindowController) -> Void) async throws -> Double {
            let helper = try LargeJSONLTests()
            let (document, window) = try helper.open(Data(contents.utf8), name: name)
            _ = try await helper.list(window)
            edit(window)
            helper.endEvent()
            #expect(document.hasUnautosavedChanges)
            let writing = DispatchSemaphore(value: 0)
            document.beforeNextLineWriteForTesting {
                writing.signal()
                Thread.sleep(forTimeInterval: 2)   // the write takes 2 s
            }
            let done = Mutex(false)
            document.saveNow { done.withLock { $0 = true } }
            #expect(await helper.waitUntil { writing.wait(timeout: .now()) == .success })
            let start = ContinuousClock.now
            editDuringSave(window)
            let afterEdit = ContinuousClock.now
            helper.endEvent()   // runs markEdited's async updateChangeCount
            Self.spin(0.3)
            helper.endEvent()
            let afterEvent = ContinuousClock.now
            #expect(await helper.waitUntil { done.withLock { $0 } })
            _ = await helper.waitUntil { !document.hasUnautosavedChanges }
            return Self.seconds(afterEvent - start)
        }

        @Test func jsonlEditDuringSave() async throws {
            var lines = (0..<LargeJSONLTests.recordCount).map(LargeJSONLTests.record)
            lines[1] = "{\"a\":1}"
            let elapsed = try await probe(name: "hang.jsonl", contents: lines.joined(separator: "\n") + "\n",
                                          edit: { $0.lineChanged(3, to: "{\"id\":3}") },
                                          editDuringSave: { $0.lineChanged(5, to: "{\"id\":5}") })
            #expect(elapsed < 1, "main thread held \(elapsed) s by an edit during a save")
        }

        @Test func jsonlUpdateChangeCountDuringSave() async throws {
            var lines = (0..<LargeJSONLTests.recordCount).map(LargeJSONLTests.record)
            lines[1] = "{\"a\":1}"
            let elapsed = try await probe(name: "hang2.jsonl", contents: lines.joined(separator: "\n") + "\n",
                                          edit: { $0.lineChanged(3, to: "{\"id\":3}") },
                                          editDuringSave: { $0.document.map { ($0 as! Document).updateChangeCount(.changeDone) } })
            #expect(elapsed < 1, "main thread held \(elapsed) s by updateChangeCount during a save")
        }

        @Test func jsonlExpandDuringSave() async throws {
            var lines = (0..<LargeJSONLTests.recordCount).map(LargeJSONLTests.record)
            lines[1] = "{\"a\":1}"
            let elapsed = try await probe(name: "hang3.jsonl", contents: lines.joined(separator: "\n") + "\n",
                                          edit: { $0.lineChanged(3, to: "{\"id\":3}") },
                                          editDuringSave: { $0.expandRecord(line: 7) })
            #expect(elapsed < 1, "main thread held \(elapsed) s by an expand during a save")
        }

        @Test func jsonlUndoDuringSave() async throws {
            var lines = (0..<LargeJSONLTests.recordCount).map(LargeJSONLTests.record)
            lines[1] = "{\"a\":1}"
            let elapsed = try await probe(name: "hang4.jsonl", contents: lines.joined(separator: "\n") + "\n",
                                          edit: { window in
                                              window.expandRecord(line: 3)
                                              Self.spin(0)
                                              (window.surface as! RecordListView).expandedRecord(ofLine: 3)!.text = "{\"id\":3}"
                                              window.collapseRecord(line: 3)
                                          },
                                          editDuringSave: { ($0.document as! Document).undoManager?.undo() })
            #expect(elapsed < 1, "main thread held \(elapsed) s by an undo during a save")
        }
    }
}

import Synchronization
