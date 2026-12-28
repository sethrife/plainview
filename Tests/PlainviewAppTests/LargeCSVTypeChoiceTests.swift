import AppKit
import Testing
import PlainviewEditor
import PlainviewKit
@testable import PlainviewApp

extension AppTests.LargeCSVSequenceTests {
    /// Holds the next save in line mode once it has its snapshot: `started` is signalled when it gets there, and it
    /// writes once `release` is, or after `timeout` seconds.
    func holdNextSave(_ document: Document, timeout: Double = 20) -> (started: DispatchSemaphore, release: DispatchSemaphore) {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        document.beforeNextLineWriteForTesting {
            started.signal()
            _ = release.wait(timeout: .now() + timeout)
        }
        return (started, release)
    }

    func fileText(_ document: Document) throws -> String {
        try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
    }

    /// Convert to semicolons, choose TSV, undo both: the comma file comes back read with commas, and redo stays.
    @Test func undoingConvertAfterAnotherTypeWasChosen() async throws {
        let original = Self.joined(Self.rows(Self.mixed))
        let (document, window) = try open(original, name: "guess.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        let initial = state(list)
        await window.convertSeparator(to: ";")
        await settle(window, list)
        document.chooseType("tsv")
        await settle(window, list)
        document.undoManager?.undo()   // Change File Type
        await settle(window, list)
        #expect(window.status.typeID == "csv")
        #expect(window.status.separator == ";")
        document.undoManager?.undo()   // Convert Separator
        await settle(window, list)
        #expect(window.status.separator == ",")
        #expect(document.problem == nil, "\(String(describing: document.problem))")
        #expect(document.undoManager?.canRedo == true)
        #expect(state(list) == initial, "\(firstDifference(state(list), initial))")
        try check(document, window, list, "undone")
        document.undoManager?.redo()   // Convert Separator
        await settle(window, list)
        #expect(window.status.separator == ";")
        try check(document, window, list, "convert redone")
        document.undoManager?.redo()   // Change File Type
        await settle(window, list)
        #expect(window.status.typeID == "tsv")
        try check(document, window, list, "type redone")
    }

    /// A type refused, here for an invalid expanded record, doesn't guess the separator again from the file as saved
    /// since it was read, whose header now reads with semicolons.
    @Test func aRefusedTypeLeavesTheGuessAlone() async throws {
        let original = Self.joined(Self.rows(Self.mixed))
        let (document, window) = try open(original, name: "refused.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        window.lineChanged(0, to: "id;note")
        await saved(document)
        await settle(window, list)
        #expect(window.status.separator == ",")
        window.expandRecord(line: 8)
        endEvent()
        let record = try #require(list.expandedRecord(ofLine: 8))
        record.text = "garbage"
        document.chooseType("tsv")
        endEvent()
        #expect(window.status.typeID == "csv")
        #expect(document.bundle?.separatorChoice?.separator == ",")
        #expect(window.status.separator == ",")
        try check(document, window, list, "refused")
    }

    /// Convert, choose TSV, undo both, redo both, saving between: the separator kept on the file follows the text.
    @Test func convertTypeUndoAndRedoKeepTheSeparatorWithTheText() async throws {
        let original = Self.joined(Self.rows(Self.mixed))
        let (document, window) = try open(original, name: "convtype.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        let url = try #require(document.fileURL)
        await window.convertSeparator(to: ";")
        await settle(window, list)
        await saved(document)
        await settle(window, list)
        let converted = try fileText(document)
        #expect(Document.readSeparatorSettings(from: url)?.separator == ";")
        document.chooseType("tsv")
        await settle(window, list)
        #expect(window.status.typeID == "tsv")
        document.undoManager?.undo()   // type
        await settle(window, list)
        #expect(window.status.typeID == "csv")
        #expect(window.status.separator == ";")
        #expect(Document.readSeparatorSettings(from: url)?.separator == ";")
        document.undoManager?.undo()   // convert
        await settle(window, list)
        #expect(window.status.separator == ",")
        #expect(document.problem == nil, "\(String(describing: document.problem))")
        await saved(document)
        await settle(window, list)
        #expect(try fileText(document) == original)
        #expect(Document.readSeparatorSettings(from: url)?.separator != ";")
        try check(document, window, list, "undone")
        document.undoManager?.redo()   // convert
        await settle(window, list)
        await saved(document)
        await settle(window, list)
        #expect(try fileText(document) == converted)
        #expect(Document.readSeparatorSettings(from: url)?.separator == ";")
        document.undoManager?.redo()   // type
        await settle(window, list)
        #expect(window.status.typeID == "tsv")
        try check(document, window, list, "redone")
    }

    /// Convert, its save writes, undo meanwhile: once that save is done the file holds the converted text, and the
    /// separator kept on it is the one that text was written with.
    @Test func theSeparatorIsWrittenWithTheTextItWasSavedWith() async throws {
        let original = Self.joined(Self.rows(Self.mixed))
        let (document, window) = try open(original, name: "attr.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        let url = try #require(document.fileURL)
        await window.convertSeparator(to: ";")
        endEvent()
        let (startedA, releaseA) = holdNextSave(document)
        let saving = Task { await saved(document) }
        #expect(await waitUntil { startedA.wait(timeout: .now()) == .success })
        document.undoManager?.undo()
        endEvent()
        // Hold the save that follows, to look at the file between the two.
        let (startedB, releaseB) = holdNextSave(document)
        releaseA.signal()
        await saving.value
        #expect(await waitUntil { startedB.wait(timeout: .now()) == .success })
        #expect(try fileText(document) != original, "the first save didn't write the converted text")
        #expect(Document.readSeparatorSettings(from: url)?.separator == ";")
        releaseB.signal()
        _ = await waitUntil { !document.hasUnautosavedChanges && !document.isWritingLines }
        await settle(window, list)
        #expect(try fileText(document) == original)
        #expect(Document.readSeparatorSettings(from: url)?.separator != ";")
        try check(document, window, list, "saved")
    }

    /// Turning the header off after Convert, before its save, keeps the old separator on the file with the old text;
    /// the save of the converted text then writes both.
    @Test func aHeaderToggleAfterConvertWaitsToWriteTheNewSeparator() async throws {
        let original = Self.joined(Self.rows(Self.mixed))
        let (document, window) = try open(original, name: "hdr.csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        let url = try #require(document.fileURL)
        await window.convertSeparator(to: ";")
        endEvent()
        window.toggleFirstRowIsHeader(nil)
        endEvent()
        #expect(try fileText(document) == original)
        #expect(Document.readSeparatorSettings(from: url)?.separator != ";", "comma text on disk kept with ';'")
        #expect(Document.readSeparatorSettings(from: url)?.firstRowIsHeader == false)
        await saved(document)
        await settle(window, list)
        #expect(try fileText(document) != original)
        #expect(Document.readSeparatorSettings(from: url) == Document.SeparatorSettings(separator: ";",
                                                                                         firstRowIsHeader: false))
        // Undo of the header turns it on again at once; the separator stays ';' with the converted text.
        document.undoManager?.undo()
        await settle(window, list)
        #expect(Document.readSeparatorSettings(from: url) == Document.SeparatorSettings(separator: ";"))
        try check(document, window, list, "header undone")
    }

    // MARK: Randomized, with types and held saves

    /// One random edit, which may be made while a save writes.
    func randomEdit(_ window: DocumentWindowController, _ list: RecordListView, _ random: inout SeededRandom) -> String {
        let count = list.lineCount
        guard count > 0 else { return "none" }
        let line = Int.random(in: 0..<min(count, 22), using: &random)
        switch Int.random(in: 0..<7, using: &random) {
        case 0:
            editRow(window, list, line, value: "E")
            return "edit \(line)"
        case 1:
            if list.expandedRecord(ofLine: line) == nil { window.lineChanged(line, to: text(list, line) + "\"") }
            return "close quote \(line)"
        case 2:
            if list.expandedRecord(ofLine: line) == nil { window.lineChanged(line, to: "\(line),\"open") }
            return "open quote \(line)"
        case 3:
            _ = window.deleteLines([line])
            return "delete \(line)"
        case 4:
            list.select(line: line)
            window.addRecordBelow(nil)
            endEvent()
            if let record = list.expandedRecord(ofLine: line + 1) {
                record.text += "N"
                window.collapseRecord(line: line + 1)
            }
            return "add below \(line)"
        case 5:
            // Typing left in an expanded record.
            window.expandRecord(line: line)
            endEvent()
            if let record = list.expandedRecord(ofLine: line) { record.text += "T" }
            return "type expanded \(line)"
        default:
            if list.expandedRecord(ofLine: line) == nil { window.lineChanged(line, to: text(list, line) + "q\"x") }
            return "quote mid \(line)"
        }
    }

    @Test(arguments: seeds(from: 100))
    func randomSequencesWithTypesAndHeldSaves(seed: UInt64) async throws {
        let original = Self.joined(Self.rows(Self.unclosed))
        let (document, window) = try open(original, name: "types-\(seed).csv")
        let list = try #require(window.surface as? RecordListView)
        await settle(window, list)
        var random = SeededRandom(seed: seed)
        var log: [String] = []
        let steps = Self.steps(24)
        for step in 0..<steps {
            let before = Self.joined(state(list))
            // Whether the content must be as before.
            var keepsContent = false
            switch Int.random(in: 0..<12, using: &random) {
            case 0, 1:
                log.append(randomEdit(window, list, &random))
            case 2:
                log.append("save")
                keepsContent = true
                await saved(document)
            case 3:
                // A save held while edits happen.
                if !document.hasUnautosavedChanges { log.append(randomEdit(window, list, &random)) }
                guard document.hasUnautosavedChanges else { break }
                // AppKit holds the main thread for an edit counted during an autosave it can't cancel, until the
                // autosave ends: a short hold keeps that from stalling the test.
                let (started, release) = holdNextSave(document, timeout: 1)
                let saving = Task { await saved(document) }
                let didStart = await waitUntil { started.wait(timeout: .now()) == .success }
                var during: [String] = []
                for _ in 0..<Int.random(in: 1...3, using: &random) { during.append(randomEdit(window, list, &random)) }
                let expected = Self.joined(state(list))
                release.signal()
                await saving.value
                await settle(window, list)
                log.append("held save(\(didStart)) [\(during.joined(separator: "; "))]")
                #expect(Self.joined(state(list)) == expected,
                        "seed \(seed) step \(step): held save changed the content [\(log.joined(separator: ", "))]")
            case 4, 5:
                log.append("undo")
                if document.undoManager?.canUndo == true { document.undoManager?.undo() }
            case 6:
                log.append("redo")
                if document.undoManager?.canRedo == true { document.undoManager?.redo() }
            case 7:
                let separator: Character = window.status.separator == "," ? ";" : ","
                log.append("separator \(separator)")
                keepsContent = true
                window.setSeparator(separator)
            case 8:
                let type = ["tsv", "csv", "jsonl", "csv"][Int.random(in: 0..<4, using: &random)]
                log.append("type \(type)")
                keepsContent = true
                document.chooseType(type)
            case 9:
                log.append("header")
                keepsContent = true
                window.toggleFirstRowIsHeader(nil)
            case 10:
                let separator: Character = window.status.separator == "," ? ";" : ","
                log.append("convert \(separator)")
                await window.convertSeparator(to: separator)
            default:
                log.append("format")
                await window.format()
            }
            await settle(window, list)
            _ = await waitUntil { !window.isSavingToRescan }
            await settle(window, list)
            if keepsContent {
                let now = Self.joined(state(list))
                #expect(now == before, "seed \(seed) step \(step): content changed: \(firstDifference(now.components(separatedBy: "\n"), before.components(separatedBy: "\n"))) [\(log.joined(separator: ", "))]")
            }
            guard window.surface === list else {
                Issue.record("seed \(seed) step \(step): left the list [\(log.joined(separator: ", "))]")
                return
            }
            try check(document, window, list, "seed \(seed) step \(step) [\(log.joined(separator: ", "))]",
                      comparesProblems: Self.comparesProblems(step: step, of: steps))
            if let problem = document.problem, !{ if case .notice = problem { true } else { false } }() {
                Issue.record("seed \(seed) step \(step): problem \(problem)")
            }
        }
        let final = Self.joined(state(list))
        await saved(document)
        await settle(window, list)
        _ = await waitUntil { !document.hasUnautosavedChanges }
        await settle(window, list)
        #expect(try fileText(document) == final, "seed \(seed): final save [\(log.joined(separator: ", "))]")
        #expect(Self.joined(state(list)) == final)
        try check(document, window, list, "seed \(seed) final")
    }
}
