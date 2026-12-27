import AppKit
import Testing
import PlainviewEditor
import PlainviewKit
@testable import PlainviewApp

/// SplitMix64, seeded, so a failing sequence can be replayed.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension AppTests {
    /// Sequences of edits, saves and changes of separator in a large CSV file, after each of which the list, the
    /// document, the file and the problems must agree: nothing typed or saved is lost or lands on another row.
    @MainActor @Suite(.serialized) final class LargeCSVSequenceTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-csv-sequences-\(UUID().uuidString)").resolvingSymlinksInPath()
        static let rowCount = DocumentWindowController.largeFileLimit / 95 + 100

        init() throws {
            _ = testController
            AppSettings.shared.disabledBundles = []
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        private var documents: [Document] = []

        isolated deinit {
            for document in documents { document.close() }
            try? FileManager.default.removeItem(at: folder)
        }

        static let pad = String(repeating: "x", count: 90)

        static func rows(_ changes: [Int: String] = [:]) -> [String] {
            var rows = ["id,note"] + (1..<rowCount).map { "\($0)," + pad }
            for (index, text) in changes { rows[index] = text }
            return rows
        }

        static func joined(_ rows: [String], ending: String = "\n") -> String { rows.map { $0 + ending }.joined() }

        /// Rows that read differently with `,` and `;`, a multi-line row, problems and a blank row.
        static let mixed: [Int: String] = [
            3: "3;\"a\nb\"", 5: "5,\"two\nlines\"", 7: "short", 10: "", 12: "12,\"x;y\nz\"", 15: "15;sixteen;x",
        ]

        /// `mixed`, with a quote never closed, which a quote typed in a later row closes once saved, joining rows.
        static let unclosed: [Int: String] = mixed.merging([17: "17,\"never"]) { $1 }

        func open(_ text: String, name: String) throws -> (Document, DocumentWindowController) {
            let url = folder.appending(path: name)
            try Data(text.utf8).write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            testController.addDocument(document)
            documents.append(document)
            document.makeWindowControllers()
            let window = try #require(document.windowControllers.first as? DocumentWindowController)
            return (document, window)
        }

        func waitUntil(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<2000 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        func endEvent() { RunLoop.current.run(until: Date()) }

        func saved(_ document: Document) async {
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
        }

        func text(_ list: RecordListView, _ line: Int) -> String { list.edits.text(ofLine: line, in: list.lines) }

        /// What the document would save, row by row: expanded records as they'd be saved.
        func state(_ list: RecordListView) -> [String] {
            let saved = list.expandedSavedLines()
            return (0..<list.lineCount).map { saved[$0] ?? text(list, $0) }
        }

        /// The file's rows, as the document's scanner finds them now.
        func fileRows(_ document: Document) throws -> [String] {
            let data = try Data(contentsOf: try #require(document.fileURL))
            var lines = LineList(file: try LineFile(data: data), scanner: document.rowScanner)
            lines.scanAll()
            let read = LineDocument(lines: lines)
            return (0..<read.count).map { read.text(ofLine: $0) }
        }

        func settle(_ window: DocumentWindowController, _ list: RecordListView) async {
            endEvent()
            _ = await waitUntil {
                list.lines.isComplete && !window.status.isChecking && !window.isSavingToRescan
                    && window.lineWork == nil
            }
            await window.undoNoticeCheckForTesting?.value
            endEvent()
        }

        /// Seeds for a randomized test: one in the normal suite, or `PLAINVIEW_SEEDS` of them for a longer run.
        nonisolated static func seeds(from first: UInt64) -> [UInt64] {
            let count = ProcessInfo.processInfo.environment["PLAINVIEW_SEEDS"].flatMap { UInt64($0) } ?? 1
            return (first..<first + max(count, 1)).map { $0 }
        }

        /// Steps of a randomized sequence: `normal`, or `PLAINVIEW_STEPS` for a longer run.
        static func steps(_ normal: Int) -> Int {
            ProcessInfo.processInfo.environment["PLAINVIEW_STEPS"].flatMap { Int($0) } ?? normal
        }

        /// Whether a randomized sequence compares the problems with a fresh check after `step`: every few steps and
        /// after the last, as a fresh check of every row takes a while.
        static func comparesProblems(step: Int, of steps: Int) -> Bool { step % 4 == 3 || step == steps - 1 }

        /// Invariants after any operation. `comparesProblems` false leaves out the comparison with a fresh check.
        func check(_ document: Document, _ window: DocumentWindowController, _ list: RecordListView, _ step: String,
                   comparesProblems: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) throws {
            let lines = try #require(document.lines)
            #expect(lines == list.lines, "\(step): list shows other lines", sourceLocation: sourceLocation)
            #expect(document.lineEdits == list.edits, "\(step): list shows other edits", sourceLocation: sourceLocation)
            #expect(lines.scansAlike(LineList(file: lines.file, scanner: document.rowScanner)),
                    "\(step): rows found with another scanner", sourceLocation: sourceLocation)
            if !document.hasUnautosavedChanges {
                let file = try fileRows(document)
                let now = state(list)
                #expect(file == now, "\(step): not edited, yet the file differs: \(firstDifference(file, now))",
                        sourceLocation: sourceLocation)
            }
            // Rows found as a scan of the file finds them, but where the document changed them.
            if document.lineEdits.isEmpty, document.lines?.isComplete == true {
                var scanned = LineList(file: lines.file, scanner: document.rowScanner)
                scanned.scanAll()
                #expect(Array(scanned.starts) == Array(lines.starts), "\(step): rows aren't those a scan finds",
                        sourceLocation: sourceLocation)
            }
            // Problems as a fresh check finds them.
            if comparesProblems, !window.status.isChecking, let expander = window.typeBundle?.recordExpander,
               list.expandedLines.isEmpty {
                let doc = LineDocument(lines: lines, edits: document.lineEdits)
                let header: (LineDocument) -> RecordContext = { doc in
                    doc.count > 0 ? expander.context(forHeader: doc.text(ofLine: 0)) : .none
                }
                let fresh = LineChecker(expander: expander).check(doc, header: header)
                // Rows checked again after a change aren't capped, as a whole check is (`LineChecker.maxEach`).
                let errors = fresh.problems.count { $0.diagnostic.severity == .error }
                guard errors < LineChecker.maxEach, fresh.problems.count - errors < LineChecker.maxEach else { return }
                let expected = fresh.problems.map { "\($0.line) \($0.diagnostic.message)" }
                let shown = window.lineProblems.map { "\($0.line) \($0.diagnostic.message)" }
                #expect(shown == expected, "\(step): problems: \(firstDifference(shown, expected))", sourceLocation: sourceLocation)
                #expect(window.status.totalProblems == fresh.errors + fresh.warnings, "\(step): total",
                        sourceLocation: sourceLocation)
                // The list marks every row with a problem.
                let byLine = Set(fresh.problems.map(\.line))
                #expect(Set(list.problems.keys) == byLine, "\(step): rows with problems in the list",
                        sourceLocation: sourceLocation)
            }
        }

        func firstDifference(_ a: [String], _ b: [String]) -> String {
            if a.count != b.count { return "counts \(a.count) vs \(b.count)" }
            for i in a.indices where a[i] != b[i] { return "row \(i): \(a[i].debugDescription) vs \(b[i].debugDescription)" }
            return "none"
        }

        func editRow(_ window: DocumentWindowController, _ list: RecordListView, _ line: Int, value: String) {
            window.expandRecord(line: line)
            endEvent()
            guard let record = list.expandedRecord(ofLine: line) else { return }
            record.text += value
            window.collapseRecord(line: line)
            endEvent()
        }

        // MARK: Randomized

        @Test(arguments: seeds(from: 1))
        func randomSequencesKeepTheFileAndTheListInStep(seed: UInt64) async throws {
            let original = Self.joined(Self.rows(Self.unclosed))
            let (document, window) = try open(original, name: "random-\(seed).csv")
            let list = try #require(window.surface as? RecordListView)
            await settle(window, list)
            var random = SeededRandom(seed: seed)
            var log: [String] = []
            let steps = Self.steps(40)
            for step in 0..<steps {
                let count = list.lineCount
                let line = Int.random(in: 0..<min(count, 20), using: &random)
                let op = Int.random(in: 0..<14, using: &random)
                var name = ""
                switch op {
                case 0:
                    name = "edit \(line)"
                    editRow(window, list, line, value: "Z")
                case 1:
                    name = "edit with break \(line)"
                    if let record = { window.expandRecord(line: line); endEvent(); return list.expandedRecord(ofLine: line) }() {
                        // The value column: after the first line's label, colon and spaces.
                        let first = record.text.prefix { $0 != "\n" }
                        let colon = first.firstIndex(of: ":").map { first.distance(from: first.startIndex, to: $0) } ?? 0
                        let rest = first.dropFirst(colon + 1)
                        let column = colon + 1 + rest.prefix { $0 == " " }.count
                        record.text += "\n" + String(repeating: " ", count: max(column, 1)) + "W"
                        window.collapseRecord(line: line)
                        endEvent()
                        // An invalid one stays expanded: leave it be.
                        if list.expandedRecord(ofLine: line) != nil {
                            record.text = record.original
                            window.collapseRecord(line: line)
                            endEvent()
                        }
                    }
                case 2:
                    name = "delete \(line)"
                    window.deleteLines([line])
                case 3:
                    name = "add below \(line)"
                    list.select(line: line)
                    window.addRecordBelow(nil)
                    endEvent()
                    if let record = list.expandedRecord(ofLine: line + 1) {
                        record.text += "N"
                        window.collapseRecord(line: line + 1)
                    }
                case 4:
                    name = "save"
                    await saved(document)
                case 5, 6:
                    name = "undo"
                    if document.undoManager?.canUndo == true { document.undoManager?.undo() }
                case 7:
                    name = "redo"
                    if document.undoManager?.canRedo == true { document.undoManager?.redo() }
                case 8:
                    let separator: Character = window.status.separator == "," ? ";" : ","
                    name = "separator \(separator)"
                    window.setSeparator(separator)
                case 9:
                    name = "format"
                    await window.format()
                case 10:
                    let separator: Character = window.status.separator == "," ? ";" : ","
                    name = "convert \(separator)"
                    await window.convertSeparator(to: separator)
                case 11:
                    name = "header"
                    window.toggleFirstRowIsHeader(nil)
                case 12:
                    // A quote that may close one left open before it once saved, joining rows.
                    name = "close quote \(line)"
                    if list.expandedRecord(ofLine: line) == nil { window.lineChanged(line, to: text(list, line) + "\"") }
                default:
                    // A quote opened in a field, which a later row's quote may close once saved.
                    name = "open quote \(line)"
                    if list.expandedRecord(ofLine: line) == nil { window.lineChanged(line, to: "\(line),\"open") }
                }
                log.append(name)
                await settle(window, list)
                // An invalid record left expanded by a problem: collapse what can.
                try check(document, window, list, "seed \(seed) step \(step) [\(log.joined(separator: ", "))]",
                          comparesProblems: Self.comparesProblems(step: step, of: steps))
                if document.problem != nil, case .notice = document.problem {} else if document.problem != nil {
                    Issue.record("seed \(seed) step \(step): problem \(String(describing: document.problem))")
                }
            }
            // Whatever is shown is what a save writes, byte for byte, though a quote may join or split its rows.
            let final = state(list)
            await saved(document)
            await settle(window, list)
            let file = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(file == Self.joined(final), "seed \(seed): final save [\(log.joined(separator: ", "))]")
            try check(document, window, list, "seed \(seed) final")
            #expect(!document.hasUnautosavedChanges)
        }

        /// Undo of everything, then redo of everything, without expand-and-type steps (whose undo keeps the typing).
        @Test(arguments: seeds(from: 11))
        func undoingEverythingPutsTheFileBack(seed: UInt64) async throws {
            let original = Self.joined(Self.rows(Self.mixed))
            let (document, window) = try open(original, name: "undoall-\(seed).csv")
            let list = try #require(window.surface as? RecordListView)
            await settle(window, list)
            let initial = state(list)
            var random = SeededRandom(seed: seed)
            var log: [String] = []
            var large = 0
            let steps = Self.steps(14)
            for step in 0..<steps {
                let line = Int.random(in: 1..<20, using: &random)
                var op = Int.random(in: 0..<7, using: &random)
                if op == 4 || op == 5 {
                    if large == 3 { op = 0 } else { large += 1 }
                }
                switch op {
                case 0:
                    log.append("delete \(line)")
                    window.deleteLines([line])
                case 1:
                    log.append("add \(line)")
                    list.select(line: line)
                    window.addRecordBelow(nil)
                    endEvent()
                    if let record = list.expandedRecord(ofLine: line + 1) {
                        record.text += "N"
                        window.collapseRecord(line: line + 1)
                    }
                case 2:
                    log.append("save")
                    await saved(document)
                case 3:
                    let separator: Character = window.status.separator == "," ? ";" : ","
                    log.append("separator \(separator)")
                    window.setSeparator(separator)
                case 4:
                    log.append("format")
                    await window.format()
                case 5:
                    let separator: Character = window.status.separator == "," ? ";" : ","
                    log.append("convert \(separator)")
                    await window.convertSeparator(to: separator)
                default:
                    log.append("header")
                    window.toggleFirstRowIsHeader(nil)
                }
                await settle(window, list)
                try check(document, window, list, "seed \(seed) step \(step) [\(log.joined(separator: ", "))]",
                          comparesProblems: Self.comparesProblems(step: step, of: steps))
            }
            let final = state(list)
            let finalSeparator = window.status.separator
            var undos = 0
            while document.undoManager?.canUndo == true, undos < 100 {
                document.undoManager?.undo()
                undos += 1
                await settle(window, list)
                try check(document, window, list, "seed \(seed) undo \(undos) [\(log.joined(separator: ", "))]",
                          comparesProblems: document.undoManager?.canUndo != true || undos % 4 == 0)
            }
            #expect(state(list) == initial, "seed \(seed) after undoing all: \(firstDifference(state(list), initial)) [\(log.joined(separator: ", "))]")
            #expect(window.status.separator == ",")
            #expect(document.problem == nil, "seed \(seed): \(String(describing: document.problem))")
            await saved(document)
            await settle(window, list)
            #expect(try String(contentsOf: try #require(document.fileURL), encoding: .utf8) == original,
                    "seed \(seed): file after undoing all [\(log.joined(separator: ", "))]")
            var redos = 0
            while document.undoManager?.canRedo == true, redos < 100 {
                document.undoManager?.redo()
                redos += 1
                await settle(window, list)
                try check(document, window, list, "seed \(seed) redo \(redos)",
                          comparesProblems: document.undoManager?.canRedo != true || redos % 4 == 0)
            }
            #expect(state(list) == final, "seed \(seed) after redoing all: \(firstDifference(state(list), final))")
            #expect(window.status.separator == finalSeparator)
            await saved(document)
            await settle(window, list)
            #expect(try fileRows(document) == final)
        }
    }
}

extension AppTests.LargeCSVSequenceTests {
    /// A type change in the list rescans rows without clearing undo: an undo step from before then works on a row
    /// that is now another row.
    @Test func undoingACollapseAfterChoosingTSVOverwritesAnotherRow() async throws {
        let original = Self.joined(Self.rows([1: "1\t\"a", 2: "b\""]))
        let (document, window) = try open(original, name: "typechange.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        #expect(list.lineCount == Self.rowCount)
        editRow(window, list, 5, value: "Z")
        #expect(text(list, 5) == "5," + Self.pad + "Z")
        await saved(document)
        document.chooseType("tsv")
        await settle(window, list)
        #expect(list.lineCount == Self.rowCount - 1)
        // Row 5 of the file is now row 4; row 5 is the file's row 6.
        #expect(text(list, 5) == "6," + Self.pad)
        let undoName = document.undoManager?.undoActionName
        document.undoManager?.undo()
        await settle(window, list)
        await saved(document)
        let file = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
        #expect(file.contains("\n6," + Self.pad + "\n"), "undo '\(undoName ?? "")' took out row 6")
    }

    /// Change the separator, edit, start a save, and while it writes undo everything: the file must end as it was.
    @Test func undoingEverythingWhileASaveWrites() async throws {
        let original = Self.joined(Self.rows(Self.mixed))
        let (document, window) = try open(original, name: "heldsave.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.setSeparator(";")
        await settle(window, list)
        editRow(window, list, 4, value: "Z")
        #expect(document.hasUnautosavedChanges)
        let writing = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        document.beforeNextLineWriteForTesting {
            writing.signal()
            _ = release.wait(timeout: .now() + 20)
        }
        let saving = Task { await saved(document) }
        #expect(await waitUntil { writing.wait(timeout: .now()) == .success })
        document.undoManager?.undo()   // collapse
        endEvent()
        document.undoManager?.undo()   // expand
        endEvent()
        document.undoManager?.undo()   // separator
        endEvent()
        #expect(window.status.separator == ",")
        release.signal()
        await saving.value
        await settle(window, list)
        _ = await waitUntil { !document.hasUnautosavedChanges }
        await settle(window, list)
        #expect(!document.hasUnautosavedChanges)
        #expect(try String(contentsOf: try #require(document.fileURL), encoding: .utf8) == original)
        try check(document, window, list, "after held save")
    }

    /// Edit, start a save, and while it writes choose another separator: saved first, then rescanned.
    @Test func changingTheSeparatorWhileASaveWrites() async throws {
        let original = Self.joined(Self.rows(Self.mixed))
        let (document, window) = try open(original, name: "heldsave2.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        editRow(window, list, 4, value: "Z")
        let writing = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        document.beforeNextLineWriteForTesting {
            writing.signal()
            _ = release.wait(timeout: .now() + 20)
        }
        let saving = Task { await saved(document) }
        #expect(await waitUntil { writing.wait(timeout: .now()) == .success })
        window.setSeparator(";")
        endEvent()
        editRow(window, list, 6, value: "Y")
        release.signal()
        await saving.value
        _ = await waitUntil { window.status.separator == ";" }
        await settle(window, list)
        _ = await waitUntil { !document.hasUnautosavedChanges }
        await settle(window, list)
        try check(document, window, list, "after separator during save")
        // Typed during the save, so saved by another before the separator changed.
        #expect(window.status.separator == ";")
        #expect(document.undoManager?.undoActionName == "Change Separator")
        let file = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
        // Read with commas, row 4 was `b"`, the end of row 3 with semicolons, and row 6 the end of `5,"two`.
        #expect(file.contains("\n\"b\"\"Z\"\n"))
        #expect(file.contains("\nlinesY\"\n"))
    }

    /// A change of separator waits for saves while the user keeps typing during each, then gives up with a notice.
    @Test func changingTheSeparatorWhileTypingDuringEverySaveGivesUp() async throws {
        let original = Self.joined(Self.rows(Self.mixed))
        let (document, window) = try open(original, name: "keeptyping.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.lineChanged(20, to: "20,typed")
        var release: DispatchSemaphore?
        for attempt in 0..<DocumentWindowController.rescanAttempts {
            let writing = DispatchSemaphore(value: 0)
            let held = DispatchSemaphore(value: 0)
            document.beforeNextLineWriteForTesting {
                writing.signal()
                _ = held.wait(timeout: .now() + 20)
            }
            release?.signal()
            if attempt == 0 { window.setSeparator(";") }
            #expect(await waitUntil { writing.wait(timeout: .now()) == .success })
            window.lineChanged(21 + attempt, to: "\(21 + attempt),typed")
            release = held
        }
        release?.signal()
        #expect(await waitUntil { document.problem != nil })
        await settle(window, list)
        #expect(document.problem == .notice("The separator didn't change because the document changed while it was "
                                            + "saved. Choose it again."))
        #expect(window.status.separator == ",")
        #expect(!window.isSavingToRescan)
        _ = await waitUntil { !document.hasUnautosavedChanges }
        await settle(window, list)
        try check(document, window, list, "after giving up")
        #expect(try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
                == Self.joined(Self.rows(Self.mixed.merging([19: "20,typed", 20: "21,typed", 21: "22,typed",
                                                             22: "23,typed"]) { $1 })))
    }

    /// Convert, then undo it while the save of the converted file writes.
    @Test func undoingConvertWhileItsSaveWrites() async throws {
        let original = Self.joined(Self.rows(Self.mixed))
        let (document, window) = try open(original, name: "heldconvert.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        await window.convertSeparator(to: ";")
        endEvent()
        #expect(window.status.separator == ";")
        let writing = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        document.beforeNextLineWriteForTesting {
            writing.signal()
            _ = release.wait(timeout: .now() + 20)
        }
        let saving = Task { await saved(document) }
        #expect(await waitUntil { writing.wait(timeout: .now()) == .success })
        document.undoManager?.undo()
        endEvent()
        #expect(window.status.separator == ",")
        release.signal()
        await saving.value
        await settle(window, list)
        _ = await waitUntil { !document.hasUnautosavedChanges }
        await settle(window, list)
        #expect(try String(contentsOf: try #require(document.fileURL), encoding: .utf8) == original)
        #expect(Document.readSeparatorSettings(from: try #require(document.fileURL))?.separator != ";")
        try check(document, window, list, "after convert undo during save")
        document.undoManager?.redo()
        await settle(window, list)
        await saved(document)
        await settle(window, list)
        try check(document, window, list, "after redo")
        #expect(Document.readSeparatorSettings(from: try #require(document.fileURL))?.separator == ";")
    }
}

extension AppTests.LargeCSVSequenceTests {
    /// A save that closes an unclosed quote merges two rows: the problems after it must follow.
    @Test func problemsAfterASaveThatMergesRows() async throws {
        let original = Self.joined(Self.rows([5: "5,\"abc", 6: "6,def", 10: "short"]))
        let (document, window) = try open(original, name: "merge.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        try check(document, window, list, "opened")
        #expect(window.lineProblems.map(\.line) == [5, 10])
        window.lineChanged(6, to: "6,de\"f")
        await settle(window, list)
        try check(document, window, list, "changed")
        await saved(document)
        await settle(window, list)
        #expect(list.lineCount == Self.rowCount - 1)
        try check(document, window, list, "saved")
        // Row 10 is row 9 now, and names the file line it is on, which hasn't moved.
        #expect(window.lineProblems.map { "\($0.line) \($0.diagnostic.message)" }
                == ["5 Line 7: Text after a closing quote is kept as part of the value.",
                    "9 Line 11: Row has 1 field; the header has 2."])
    }

    /// The same with the quote closed by a collapse that's still expanded when saved.
    @Test func problemsAfterAnAutosaveThatMergesRows() async throws {
        let original = Self.joined(Self.rows([5: "5,\"abc", 6: "6,def", 10: "short"]))
        let (document, window) = try open(original, name: "merge2.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        editRow(window, list, 6, value: "\"")
        #expect(text(list, 6) == "6,\"def\"\"\"")
        _ = await waitUntil { !document.hasUnautosavedChanges }
        await settle(window, list)
        try check(document, window, list, "autosaved")
        #expect(list.lineCount == Self.rowCount - 1)
        #expect(text(list, 5) == "5,\"abc\n6,\"def\"\"\"")
        #expect(window.lineProblems.map(\.line) == [5, 9])
    }
}

extension AppTests.LargeCSVSequenceTests {
    /// A save whose file is scanned again and reads fewer rows, with a change made while it wrote: the change must
    /// stay on its row.
    @Test func aChangeDuringASaveThatMergesRowsStaysOnItsRow() async throws {
        let original = Self.joined(Self.rows([5: "5,\"abc", 6: "6,def"]))
        let (document, window) = try open(original, name: "mergeduring.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.lineChanged(6, to: "6,de\"f")
        let writing = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        document.beforeNextLineWriteForTesting {
            writing.signal()
            _ = release.wait(timeout: .now() + 20)
        }
        let saving = Task { await saved(document) }
        #expect(await waitUntil { writing.wait(timeout: .now()) == .success })
        // Typed while the save writes: row 20 of the document as it is.
        #expect(text(list, 20) == "20," + Self.pad)
        window.lineChanged(20, to: "20,changed")
        release.signal()
        await saving.value
        await settle(window, list)
        // Rows 5 and 6 are one row now: the change is on row 19, which holds file row 20.
        #expect(text(list, 19) == "20,changed")
        #expect(text(list, 20) == "21," + Self.pad)
        try check(document, window, list, "after the save")
        await saved(document)
        await settle(window, list)
        let file = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
        #expect(file.contains("\n20,changed\n"))
        #expect(file.contains("\n21," + Self.pad + "\n"), "row 21 was overwritten")
        #expect(!file.contains("\n20," + Self.pad + "\n"), "row 20 kept its old text")
        try check(document, window, list, "saved again")
    }

    /// A change during a save to one of the rows the save joins keeps the rows as the user has them, as one row of
    /// text, which the next save writes.
    @Test func aChangeDuringASaveToARowItJoinsIsKept() async throws {
        let original = Self.joined(Self.rows([5: "5,\"abc", 6: "6,def"]))
        let (document, window) = try open(original, name: "mergedjoined.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.lineChanged(6, to: "6,de\"f")
        let writing = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        document.beforeNextLineWriteForTesting {
            writing.signal()
            _ = release.wait(timeout: .now() + 20)
        }
        let saving = Task { await saved(document) }
        #expect(await waitUntil { writing.wait(timeout: .now()) == .success })
        window.lineChanged(5, to: "5,\"xyz")
        release.signal()
        await saving.value
        await settle(window, list)
        #expect(list.lineCount == Self.rowCount - 1)
        #expect(text(list, 5) == "5,\"xyz\n6,de\"f")
        #expect(document.hasUnautosavedChanges)
        try check(document, window, list, "after the save")
        await saved(document)
        await settle(window, list)
        try check(document, window, list, "saved again")
        #expect(try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
                == Self.joined(Self.rows([5: "5,\"xyz", 6: "6,de\"f"])))
    }
}

extension AppTests.LargeCSVSequenceTests {
    /// An expanded record below rows that a save merges: typing in it afterwards must change its own row.
    @Test func anExpandedRecordBelowRowsASaveMergesKeepsItsRow() async throws {
        let original = Self.joined(Self.rows([5: "5,\"abc", 6: "6,def"]))
        let (document, window) = try open(original, name: "mergerecord.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.expandRecord(line: 20)
        endEvent()
        window.lineChanged(6, to: "6,de\"f")
        await saved(document)
        await settle(window, list)
        #expect(list.expandedLines == [19])
        let record = try #require(list.expandedRecord(ofLine: 19))
        #expect(record.original == "20," + Self.pad)
        record.text += "Z"
        window.collapseRecord(line: record.line)
        endEvent()
        await saved(document)
        let file = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
        #expect(file.contains("\n21," + Self.pad + "\n"), "row 21 was overwritten")
        #expect(file.contains("\n20," + Self.pad + "Z\n"))
    }

    /// An expanded record on a row a save joins to the row before goes: what it held was saved.
    @Test func anExpandedRecordOnARowASaveJoinsGoes() async throws {
        let original = Self.joined(Self.rows([5: "5,\"abc", 6: "6,def"]))
        let (document, window) = try open(original, name: "mergedrecord.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.expandRecord(line: 6)
        endEvent()
        let record = try #require(list.expandedRecord(ofLine: 6))
        record.text = "id:   6\nnote: de\"f"
        await saved(document)
        await settle(window, list)
        #expect(list.expandedLines.isEmpty)
        #expect(text(list, 5) == "5,\"abc\n6,\"de\"\"f\"")
        #expect(!document.hasUnautosavedChanges)
        try check(document, window, list, "saved")
    }
}

extension AppTests.LargeCSVSequenceTests {
    /// Close an unclosed quote by editing the next row, let it save, then undo: the rows the undo steps name are other
    /// rows now, so undo is cleared, with a notice, rather than change a row it doesn't mean.
    @Test func undoingTheEditThatClosedAQuoteAfterItSaved() async throws {
        let original = Self.joined(Self.rows([5: "5,\"abc", 6: "6,def"]))
        let (document, window) = try open(original, name: "mergeundo.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.expandRecord(line: 6)
        endEvent()
        let record = try #require(list.expandedRecord(ofLine: 6))
        record.text = "id:   6\nnote: de\"f"
        window.collapseRecord(line: 6)
        endEvent()
        #expect(document.undoManager?.canUndo == true)
        await saved(document)
        await settle(window, list)
        #expect(list.lineCount == Self.rowCount - 1)
        #expect(document.undoManager?.canUndo == false)
        #expect(document.problem == .notice("Undo isn't available because saving changed where rows end, as a quote "
                                            + "now opens or closes elsewhere."))
        document.undoManager?.undo()
        endEvent()
        await saved(document)
        await settle(window, list)
        let file = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
        #expect(file == Self.joined(Self.rows([5: "5,\"abc", 6: "6,\"de\"\"f\""])))
        #expect(file.contains("\n7," + Self.pad + "\n"), "row 7 was overwritten")
        try check(document, window, list, "after undo")
    }
}

extension AppTests.LargeCSVSequenceTests {
    /// An edit that opens a quote a later row closes: after the save the rows are as a scan finds them.
    @Test func anEditThatOpensAQuoteSplitsNothingWrongly() async throws {
        let original = Self.joined(Self.rows([12: "12,\"x\ny\""]))
        let (document, window) = try open(original, name: "open.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.lineChanged(6, to: "6,\"abc")
        await settle(window, list)
        await saved(document)
        await settle(window, list)
        // The quote opened in row 6 runs to the quote in row 12, which then opens one left unclosed.
        #expect(text(list, 6).hasPrefix("6,\"abc\n7,"))
        try check(document, window, list, "opened quote saved")
    }

    /// The rows of a file whose save needs them found again are found on the save's own thread, not the main one.
    @Test func aSaveFindsRowsAgainAwayFromTheMainThread() async throws {
        let original = Self.joined(Self.rows([5: "5,\"abc", 6: "6,def"]))
        let (document, window) = try open(original, name: "thread.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.lineChanged(6, to: "6,de\"f")
        await saved(document)
        await settle(window, list)
        #expect(document.rescanThreadsForTesting == [false])
        #expect(list.lineCount == Self.rowCount - 1)
        try check(document, window, list, "saved")
    }
}

extension AppTests.LargeCSVSequenceTests {
    @Test func closingWhileConvertRuns() async throws {
        let original = Self.joined(Self.rows(Self.mixed))
        let (document, window) = try open(original, name: "closeconvert.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        let running = Task { await window.convertSeparator(to: ";") }
        _ = await waitUntil { window.lineWork != nil }
        document.close()
        await running.value
        #expect(try String(contentsOf: try #require(document.fileURL), encoding: .utf8) == original)
        #expect(Document.readSeparatorSettings(from: try #require(document.fileURL))?.separator != ";")
    }

    @Test func aSeparatorChangeAndItsUndoLeaveNoEditedMark() async throws {
        let (document, window) = try open(Self.joined(Self.rows(Self.mixed)), name: "mark.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.setSeparator(";")
        await settle(window, list)
        try await Task.sleep(for: .milliseconds(50))
        endEvent()
        #expect(!document.appKitCountsAnEdit)
        #expect(!document.hasUnautosavedChanges)
        document.undoManager?.undo()
        await settle(window, list)
        try await Task.sleep(for: .milliseconds(50))
        endEvent()
        #expect(!document.appKitCountsAnEdit)
        #expect(!document.hasUnautosavedChanges)
        window.toggleFirstRowIsHeader(nil)
        await settle(window, list)
        try await Task.sleep(for: .milliseconds(50))
        endEvent()
        #expect(!document.appKitCountsAnEdit)
        #expect(!document.hasUnautosavedChanges)
    }
}
