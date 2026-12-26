import AppKit
import Testing
import PlainviewKit
@testable import PlainviewApp

extension AppTests {
    @MainActor @Suite(.serialized) final class LineModeTests {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plainview-lines-\(UUID().uuidString)").resolvingSymlinksInPath()
        static let recordCount = DocumentWindowController.largeFileLimit / 90 + 100
        private var opened: [Document] = []

        init() throws {
            _ = testController
            AppSettings.shared.disabledBundles = []
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        isolated deinit {
            for document in opened { document.close() }
            try? FileManager.default.removeItem(at: folder)
        }

        static func record(_ n: Int) -> String {
            "{\"id\":\(n),\"name\":\"row \(n)\",\"pad\":\"" + String(repeating: "x", count: 60) + "\"}"
        }

        static var contents: String { (0..<recordCount).map(record).joined(separator: "\n") + "\n" }

        func open(_ data: Data, name: String = "big.jsonl") throws -> Document {
            let url = folder.appending(path: name)
            try data.write(to: url)
            let document = try Document(contentsOf: url, ofType: "public.data")
            opened.append(document)
            return document
        }

        func open(_ text: String = LineModeTests.contents, name: String = "big.jsonl") throws -> Document {
            try open(Data(text.utf8), name: name)
        }

        @Test func largeJSONLIsMappedNotDecoded() throws {
            let document = try open()
            #expect(document.isLineMode)
            #expect(document.text.isEmpty)
            #expect(document.format == .standard)
            var lines = try #require(document.lines)
            lines.scanAll()
            #expect(lines.count == Self.recordCount)
        }

        @Test func largeJSONLOpenedThroughALinkIsMapped() throws {
            let target = folder.appending(path: "target.jsonl")
            try Data(Self.contents.utf8).write(to: target)
            let link = folder.appending(path: "link.jsonl")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            let document = try Document(contentsOf: link, ofType: "public.data")
            opened.append(document)
            #expect(document.isLineMode)
            #expect(document.text.isEmpty)
        }

        @Test func otherFilesAreDecodedAsBefore() throws {
            #expect(try !open("{\"a\":1}\n", name: "small.jsonl").isLineMode)
            #expect(try !open(Self.contents, name: "big.txt").isLineMode)
            var utf16 = Data([0xFF, 0xFE])
            utf16.append(Self.contents.data(using: .utf16LittleEndian)!)
            #expect(try !open(utf16, name: "wide.jsonl").isLineMode)
        }

        @Test func mixedLineEndingsUseLineMode() throws {
            let document = try open("{\"crlf\":true}\r\n" + Self.contents)
            #expect(document.isLineMode)
            #expect(document.format.lineEnding == .mixed)
        }

        @Test func openingThroughTheDocumentControllerReadsOnTheMainThread() async throws {
            let url = folder.appending(path: "opened.jsonl")
            try Data(Self.contents.utf8).write(to: url)
            // A read away from the main thread would trap in `MainActor.assumeIsolated`.
            let document: NSDocument? = await withCheckedContinuation { done in
                testController.openDocument(withContentsOf: url, display: false) { document, _, _ in done.resume(returning: document) }
            }
            let opened = try #require(document as? Document)
            self.opened.append(opened)
            #expect(opened.isLineMode)
        }

        @Test func leavingLineModeDecodesTheFile() throws {
            let document = try open()
            try document.leaveLineMode()
            #expect(!document.isLineMode)
            #expect(document.text == Self.contents)
        }

        @Test func enteringLineModeMapsTheFile() throws {
            let document = try open(Self.contents, name: "big.txt")
            document.chooseType("jsonl")
            #expect(document.enterLineMode())
            #expect(document.isLineMode)
            #expect(document.text.isEmpty)
        }

        @Test func lineModeNeedsTheFileToHoldTheText() throws {
            let document = try open(Self.contents, name: "big.txt")
            document.chooseType("jsonl")
            document.text = "changed"
            document.textDidChange()
            #expect(!document.enterLineMode())
        }

        @Test func aFileThatCanNoLongerBeReadKeepsLineMode() throws {
            let document = try open()
            // Not text: the revert fails, and the document still holds the mapped file.
            try Data([0x00, 0x01, 0xFF, 0xFE, 0x00]).write(to: document.fileURL!)
            #expect(throws: (any Error).self) { try document.revert(toContentsOf: document.fileURL!, ofType: "public.data") }
            #expect(document.isLineMode)
        }

        @Test func emptyDraftChecksDoNotDecode() throws {
            let document = try open()
            #expect(!document.isPlainviewDraft)
            #expect(document.displayName == "big.jsonl")
        }

        // MARK: Saving

        /// Completes the document's list, as the window's scan does.
        func scanned(_ document: Document) {
            var lines = document.lines!
            lines.scanAll()
            document.linesScanned(lines)
        }

        func saved(_ document: Document) async {
            await withCheckedContinuation { done in document.saveNow { done.resume() } }
        }

        func save(_ document: Document, to url: URL, for operation: NSDocument.SaveOperationType) async -> (any Error)? {
            await withCheckedContinuation { done in
                document.save(to: url, ofType: "public.data", for: operation) { done.resume(returning: $0) }
            }
        }

        static func expected(changing line: Int, to text: String) -> String { expected([line: text]) }

        static func expected(_ changes: [Int: String]) -> String {
            var expected = contents.split(separator: "\n", omittingEmptySubsequences: false)
            for (line, text) in changes { expected[line] = Substring(text) }
            return expected.joined(separator: "\n")
        }

        @Test func savingWritesOnlyTheChangedLine() async throws {
            let document = try open()
            scanned(document)
            let before = try Data(contentsOf: document.fileURL!)
            document.replaceLine(5, with: "{\"id\":5}")
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            #expect(!document.hasUnautosavedChanges)
            let after = try Data(contentsOf: document.fileURL!)
            #expect(String(decoding: after, as: UTF8.self) == Self.expected(changing: 5, to: "{\"id\":5}"))
            #expect(after.count == before.count - Self.record(5).utf8.count + 8)
            // The document now maps the new file and has no changes left.
            #expect(document.lineEdits.isEmpty)
            #expect(document.lines?.text(ofLine: 5) == "{\"id\":5}")
            #expect(document.lines?.isComplete == true)
            #expect(document.problem == nil)
        }

        @Test func aSaveTellsTheWindowOnceTheNewFileIsMapped() async throws {
            let document = try open()
            scanned(document)
            let old = document.lines!.file.id
            var mapped: [UUID] = []
            var fromRecords: [[Int]] = []
            document.onLinesSaved = {
                mapped.append(document.lines!.file.id)
                fromRecords.append($0)
            }
            document.expandedLinesSource = { [3: "[]"] }
            document.replaceLine(1, with: "{}")
            await saved(document)
            #expect(mapped.count == 1)
            #expect(mapped.first != old)
            // With the lines it wrote from expanded records, which the window checks again.
            #expect(fromRecords == [[3]])
        }

        /// Runs `during` on the main thread once the next save has taken its snapshot, before that save finishes:
        /// taking the snapshot asks for the expanded lines, and `during` is queued from there.
        func duringNextSave(_ document: Document, expanded: @escaping () -> [Int: String] = { [:] },
                            _ during: @escaping () -> Void) {
            var first = true
            document.expandedLinesSource = {
                if first {
                    first = false
                    DispatchQueue.main.async { during() }
                }
                return expanded()
            }
        }

        /// A line of the file on disk.
        func line(_ document: Document, _ n: Int) throws -> String {
            String(try String(contentsOf: document.fileURL!, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)[n])
        }

        /// Writes over a file in place, as some programs do, rather than replacing it.
        func rewriteInPlace(_ url: URL, with text: String) throws {
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        }

        @Test func changesMadeDuringASaveAreKept() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(1, with: "{}")
            duringNextSave(document) { document.replaceLine(2, with: "[]") }
            await saved(document)
            #expect(document.lines?.text(ofLine: 1) == "{}")
            #expect(document.lines?.text(ofLine: 2) == Self.record(2))
            #expect(document.lineEdits.changedLines == [2])
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            #expect(document.lines?.text(ofLine: 2) == "[]")
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func undoingDuringASaveIsSavedToo() async throws {
            let document = try open()
            scanned(document)
            let original = document.lines!.text(ofLine: 1)
            document.replaceLine(1, with: "{}")
            var editedDuring = false
            duringNextSave(document) {
                document.replaceLine(1, with: original)   // undo, while "{}" is being written
                editedDuring = document.hasUnautosavedChanges
            }
            await saved(document)
            // The change being written isn't on disk yet: quitting now must still save.
            #expect(editedDuring)
            #expect(try line(document, 1) == "{}")
            #expect(document.lineEdits.changedLines == [1] && document.lineEdits.replacement(ofLine: 1) == original)
            #expect(document.hasUnautosavedChanges)
            // Another save follows by itself.
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(try line(document, 1) == original)
            #expect(document.lineEdits.isEmpty)
        }

        @Test func deletedAndAddedLinesAreSaved() async throws {
            let document = try open()
            scanned(document)
            let lines = try #require(document.lines)
            var edits = document.lineEdits
            edits.delete(0..<1)
            edits.insert(["{\"added\":true}"], at: 1)
            document.setLineEdits(edits)
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            var expected = LineModeTests.contents.components(separatedBy: "\n")
            expected.removeFirst()
            expected.insert("{\"added\":true}", at: 1)
            #expect(text == expected.joined(separator: "\n"))
            #expect(document.lineEdits.isEmpty)
            #expect(!document.hasUnautosavedChanges)
            #expect(document.lines?.count == lines.count)
        }

        @Test func linesMovedDuringASaveAreSavedAgain() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(0, with: "{\"first\":1}")
            // While the save writes, line 1 goes.
            duringNextSave(document) {
                var edits = document.lineEdits
                edits.delete(1..<2)
                document.setLineEdits(edits)
            }
            let old = document.lines!.file.id
            await saved(document)
            // Saved again: the document reads the old file until then, with a change left to save.
            #expect(reads(document, old))
            #expect(document.hasUnautosavedChanges)
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            let text = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let original = LineModeTests.contents.split(separator: "\n", omittingEmptySubsequences: false)
            #expect(lines[0] == "{\"first\":1}")
            #expect(lines[1] == original[2])
            #expect(document.lineEdits.isEmpty)
        }

        /// Whether the document reads lines of a file other than the one it maps, by its id: only a save during which
        /// lines moved leaves it reading the file it saved over.
        func reads(_ document: Document, _ file: UUID) -> Bool {
            document.lines?.file.id != file && document.lineEdits.runs.contains { run in
                if case .list(let list, _) = run { list.file.id == file } else { false }
            }
        }

        /// The file's records, changed by `change`, as the file's text.
        static func expected(_ change: (inout [String]) -> Void) -> String {
            var records = (0..<recordCount).map(record)
            change(&records)
            return records.joined(separator: "\n") + "\n"
        }

        /// The document's lines, joined as the file holds them.
        func documentText(_ document: Document) -> String {
            let lines = document.lines!
            let edits = document.lineEdits
            return (0..<edits.count(in: lines)).map { edits.text(ofLine: $0, in: lines) }.joined(separator: "\n") + "\n"
        }

        @Test func aSaveDuringWhichLinesMovedLeavesTheDocumentAsItIsAndSavesAgain() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(0, with: "{\"first\":1}")
            var told: [[Int]] = []
            duringNextSave(document) {
                var edits = document.lineEdits
                edits.delete(1..<3)
                edits.insert(["{\"added\":1}"], at: 4)
                document.setLineEdits(edits)
            }
            document.onLinesSaved = { told.append($0) }
            let old = document.lines!.file.id
            await saved(document)
            let expected = Self.expected { records in
                records[0] = "{\"first\":1}"
                records.removeSubrange(1..<3)
                records.insert("{\"added\":1}", at: 4)
            }
            // The save wrote the document as it was when it started; the document is as it is now, still to save.
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == Self.expected(changing: 0, to: "{\"first\":1}"))
            #expect(reads(document, old))
            #expect(documentText(document) == expected)
            #expect(document.hasUnautosavedChanges)
            #expect(told == [[]])
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == expected)
            #expect(document.lineEdits.isEmpty)
            #expect(documentText(document) == expected)
            #expect(!document.appKitCountsAnEdit)
        }

        @Test func anExpandedRecordIsSavedThroughLinesMovedDuringASave() async throws {
            let document = try open()
            scanned(document)
            // Line 5's record moves to line 4 with its line, as the window moves it.
            var expanded = [5: "{\"x\":5}"]
            var told: [[Int]] = []
            duringNextSave(document, expanded: { expanded }) {
                var edits = document.lineEdits
                edits.delete(1..<2)
                document.setLineEdits(edits)
                expanded = [4: "{\"x\":5}"]
            }
            document.onLinesSaved = { told.append($0) }
            document.textDidChange()   // as the window does when an expanded record is edited
            await saved(document)
            #expect(try line(document, 5) == "{\"x\":5}")
            #expect(document.hasUnautosavedChanges)
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            let expected = Self.expected { records in
                records[5] = "{\"x\":5}"
                records.remove(at: 1)
            }
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == expected)
            #expect(document.lineEdits.isEmpty)
            // The first save's lines read the old file, the second's what it wrote, line 4 now.
            #expect(told == [[], [4]])
        }

        @Test func linesMovedWhileTheSnapshotIsTakenLeaveTheRecordsToTheNextSave() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(1, with: "{}")
            var once = true
            // The window's expanded lines are asked for while the snapshot is taken: delete a line then. Line 5's
            // record moves to line 4 with its line, as the window moves it.
            document.expandedLinesSource = {
                guard once else { return [4: "{\"x\":5}"] }
                once = false
                var edits = document.lineEdits
                edits.delete(0..<1)
                document.setLineEdits(edits)
                return [4: "{\"x\":5}"]
            }
            var told: [[Int]] = []
            document.onLinesSaved = { told.append($0) }
            await saved(document)
            // The record isn't written onto line 4 as the changes were before the delete, old line 4: this save
            // writes the lines as they are, and leaves the record to the next.
            let deleted = Self.expected { $0[1] = "{}"; $0.remove(at: 0) }
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == deleted)
            #expect(document.hasUnautosavedChanges)
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8)
                    == Self.expected { $0[1] = "{}"; $0[5] = "{\"x\":5}"; $0.remove(at: 0) })
            #expect(document.lineEdits.isEmpty)
            #expect(told == [[], [4]])
        }

        @Test func aFailedSaveAfterLinesMovedKeepsThemAndTheNextOneWorks() async throws {
            let document = try open()
            scanned(document)
            let lines = document.lines!.file.id
            var edits = document.lineEdits
            edits.delete(0..<1)
            document.setLineEdits(edits)
            // And during the save that fails.
            duringNextSave(document) {
                var edits = document.lineEdits
                edits.insert(["{\"added\":1}"], at: 2)
                document.setLineEdits(edits)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            await saved(document)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            guard case .saveFailed = document.problem else { Issue.record("expected a failed save"); return }
            let expected = Self.expected { $0.remove(at: 0); $0.insert("{\"added\":1}", at: 2) }
            #expect(document.lines?.file.id == lines)
            #expect(documentText(document) == expected)
            #expect(document.hasUnautosavedChanges)
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == Self.contents)
            document.retrySave()
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(document.problem == nil)
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == expected)
            #expect(document.lineEdits.isEmpty)
        }

        @Test func linesAreReplacedBeforeTheScanEnds() throws {
            let document = try open()
            document.replaceLine(0, with: "{}")   // scans the start, as the window shows it
            let lines = try #require(document.lines)
            try #require(!lines.isComplete && lines.count > 1)
            var edits = document.lineEdits
            edits.replace(line: 1, with: "{}", original: lines.text(ofLine: 1))
            document.setLineEdits(edits)
            #expect(document.lineEdits.replacement(ofLine: 1) == "{}")
            #expect(document.hasUnautosavedChanges)
        }

        @Test func linesAreDeletedAndAddedOnlyOnceTheScanEnds() async {
            await #expect(processExitsWith: .failure) {
                try await MainActor.run {
                    let folder = FileManager.default.temporaryDirectory.appending(path: "plainview-exit-\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let url = folder.appending(path: "big.jsonl")
                    try Data(LineModeTests.contents.utf8).write(to: url)
                    let document = try Document(contentsOf: url, ofType: "public.data")
                    guard document.lines?.isComplete == false else { return }
                    var edits = document.lineEdits
                    edits.delete(0..<1)
                    document.setLineEdits(edits)
                }
            }
        }

        @Test func anExpandedRecordOnALineAddedPastTheFilesEndIsSaved() async throws {
            let document = try open()
            scanned(document)
            var edits = document.lineEdits
            edits.insert([""], at: Self.recordCount)
            document.setLineEdits(edits)
            document.expandedLinesSource = { [Self.recordCount: "{\"new\":1}"] }
            await saved(document)
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == Self.contents + "{\"new\":1}\n")
            #expect(document.lineEdits.isEmpty)
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func undoingADeleteDuringASaveIsSavedToo() async throws {
            let document = try open()
            scanned(document)
            let lines = try #require(document.lines)
            var deleted = document.lineEdits
            deleted.delete(2..<3)
            let kept = document.lineEdits.absolute(in: lines)
            document.setLineEdits(deleted)
            duringNextSave(document) {
                // Undo, as the window keeps it: made apart from the file, and taken back against the file mapped now.
                document.setLineEdits(kept.relative(to: document.lines!))
            }
            await saved(document)
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == Self.expected { $0.remove(at: 2) })
            #expect(reads(document, lines.file.id))
            #expect(documentText(document) == Self.contents)
            #expect(document.hasUnautosavedChanges)
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == Self.contents)
            #expect(document.lineEdits.isEmpty)
        }

        @Test func linesMovedBeforeASaveAndChangedDuringItAreKept() async throws {
            let document = try open()
            scanned(document)
            var edits = document.lineEdits
            edits.delete(0..<1)
            document.setLineEdits(edits)
            // Only replaced during the save: the new file lines up with the document.
            duringNextSave(document) { document.replaceLine(3, with: "{\"during\":1}") }
            await saved(document)
            let deleted = Self.expected { $0.remove(at: 0) }
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == deleted)
            #expect(document.lineEdits.changedLines == [3])
            #expect(document.lines?.file.data.count == deleted.utf8.count)
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8)
                    == Self.expected { $0.remove(at: 0); $0[3] = "{\"during\":1}" })
        }

        @Test func savesStartedDuringASaveWriteTheirOwnChanges() async throws {
            let document = try open()
            scanned(document)
            let copy = folder.appending(path: "copy.jsonl")
            var copied = false, autosaved = false
            var copyError: (any Error)?
            document.replaceLine(1, with: "{}")
            duringNextSave(document) {
                document.replaceLine(2, with: "[]")
                // A Save To starts at once, while an autosave waits for the save under way.
                document.save(to: copy, ofType: "public.data", for: .saveToOperation) { copyError = $0; copied = true }
                document.replaceLine(3, with: "[3]")
                document.autosave(withImplicitCancellability: false) { _ in autosaved = true }
            }
            await saved(document)
            #expect(await waitUntil { copied && autosaved })
            #expect(copyError == nil)
            // The copy holds the changes made when it was asked for.
            #expect(try String(contentsOf: copy, encoding: .utf8) == Self.expected([1: "{}", 2: "[]"]))
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == Self.expected([1: "{}", 2: "[]", 3: "[3]"]))
            #expect(document.lineEdits.isEmpty)
        }

        @Test func savingAsDuringASaveSavesEveryChangeInTheNewFile() async throws {
            let document = try open()
            scanned(document)
            let old = document.fileURL!
            let new = folder.appending(path: "new.jsonl")
            var savedAs = false
            var saveAsError: (any Error)?
            document.replaceLine(1, with: "{}")
            duringNextSave(document) {
                document.replaceLine(2, with: "[]")
                document.save(to: new, ofType: "public.data", for: .saveAsOperation) { saveAsError = $0; savedAs = true }
            }
            await saved(document)
            #expect(await waitUntil { savedAs })
            #expect(saveAsError == nil)
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(document.fileURL == new)
            #expect(try String(contentsOf: new, encoding: .utf8) == Self.expected([1: "{}", 2: "[]"]))
            #expect(try String(contentsOf: old, encoding: .utf8) == Self.expected(changing: 1, to: "{}"))
            #expect(document.lineEdits.isEmpty)
            #expect(document.lines?.text(ofLine: 2) == "[]")
            // The new file is the one mapped.
            document.replaceLine(5, with: "[5]")
            await saved(document)
            #expect(try String(contentsOf: new, encoding: .utf8) == Self.expected([1: "{}", 2: "[]", 5: "[5]"]))
        }

        @Test func collapsingDuringASaveLeavesNoChangeBehind() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(3, with: "{\"old\":1}")
            var expanded = [3: "{\"new\":1}"]
            duringNextSave(document, expanded: { expanded }) {
                // Collapsed while the save writes the record: the change is what is being written.
                expanded = [:]
                document.replaceLine(3, with: "{\"new\":1}")
            }
            await saved(document)
            #expect(document.lines?.text(ofLine: 3) == "{\"new\":1}")
            #expect(document.lineEdits.isEmpty)
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func aFileRewrittenInPlaceLeavesTheLinesAsTheyWere() async throws {
            let document = try open()
            try await Task.sleep(for: .milliseconds(20))
            // Shorter, so bytes past its end would fault if the file itself were mapped. Before the scan, which would
            // bring the old bytes in.
            try rewriteInPlace(document.fileURL!, with: "{\"other\":1}\n")
            try #require(document.lines?.file.data.prefix(200) == Data(Self.contents.utf8).prefix(200))
            scanned(document)
            #expect(document.lines?.text(ofLine: Self.recordCount - 1) == Self.record(Self.recordCount - 1))
            document.replaceLine(1, with: "{}")
            document.checkDisk()
            #expect(document.problem == .changedOnDisk)
            document.keepMine()
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == Self.expected(changing: 1, to: "{}"))
            // The file mapped after the save is a private copy too.
            try await Task.sleep(for: .milliseconds(20))
            try rewriteInPlace(document.fileURL!, with: "{\"other\":2}\n")
            #expect(document.lines?.text(ofLine: 1) == "{}")
            #expect(document.lines?.text(ofLine: Self.recordCount - 1) == Self.record(Self.recordCount - 1))
        }

        @Test func aFileEnteredInLineModeIsAPrivateCopy() throws {
            let document = try open(Self.contents, name: "big.txt")
            document.chooseType("jsonl")
            #expect(document.enterLineMode())
            try rewriteInPlace(document.fileURL!, with: "{\"other\":1}\n")
            var lines = try #require(document.lines)
            try #require(lines.file.data.prefix(200) == Data(Self.contents.utf8).prefix(200))
            lines.scanAll()
            #expect(lines.count == Self.recordCount)
        }

        @Test func aChangeMadeWhileTheSnapshotIsTakenIsKept() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(1, with: "{}")
            var once = true
            // The window's expanded lines are asked for while the snapshot is taken: change a line then.
            document.expandedLinesSource = {
                if once { once = false; document.replaceLine(2, with: "[]") }
                return [:]
            }
            await saved(document)
            #expect(document.lines?.text(ofLine: 1) == "{}")
            #expect(document.lines?.text(ofLine: 2) == Self.record(2))
            #expect(document.lineEdits.changedLines == [2])
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            #expect(document.lines?.text(ofLine: 2) == "[]")
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func expandedRecordsAreSavedAsOneLine() async throws {
            let document = try open()
            scanned(document)
            document.expandedLinesSource = { [3: "{\"id\":3,\"x\":true}"] }
            document.textDidChange()   // as the window does when an expanded record is edited
            await saved(document)
            #expect(document.lines?.text(ofLine: 3) == "{\"id\":3,\"x\":true}")
            // The record holds the line: no change is left to bring the old text back.
            #expect(document.lineEdits.isEmpty)
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func anExpandedRecordWinsOverAnOlderChangeToItsLine() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(3, with: "{\"old\":1}")
            document.expandedLinesSource = { [3: "{\"new\":1}"] }
            await saved(document)
            #expect(document.lines?.text(ofLine: 3) == "{\"new\":1}")
            #expect(document.lineEdits.isEmpty)
        }

        @Test func aSaveTellsTheWindowEvenWithANoticeShowing() async throws {
            let document = try open()
            scanned(document)
            document.show(notice: "Something to say.")
            var told = 0
            document.onStateChange = { told += 1 }
            document.replaceLine(2, with: "{}")
            await saved(document)
            // The notice stays, but the window hears of the save, so a change waiting for it, such as leaving the
            // list, still happens.
            #expect(document.problem == .notice("Something to say."))
            #expect(told == 1)
        }

        @Test func undoingEveryChangeClearsEdited() throws {
            let document = try open()
            scanned(document)
            let original = document.lines!.text(ofLine: 7)
            document.replaceLine(7, with: "{}")
            #expect(document.isDocumentEdited)
            document.replaceLine(7, with: original)
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func aChangedExpandedRecordKeepsTheDocumentEdited() throws {
            let document = try open()
            scanned(document)
            let original = document.lines!.text(ofLine: 7)
            document.expandedLinesSource = { [3: "{}"] }
            document.replaceLine(7, with: "{}")
            document.replaceLine(7, with: original)
            #expect(document.hasUnautosavedChanges)
        }

        @Test func savingWaitsForTheScan() async throws {
            let document = try open()
            document.replaceLine(0, with: "{}")
            let save = Task { await saved(document) }
            try await Task.sleep(for: .milliseconds(50))
            #expect(document.hasUnautosavedChanges)
            scanned(document)
            await save.value
            #expect(!document.hasUnautosavedChanges)
            #expect(document.lines?.text(ofLine: 0) == "{}")
        }

        @Test func aSaveByAppKitScansTheRestItself() async throws {
            // As when quitting or closing: AppKit autosaves without waiting for the window's scan.
            let document = try open()
            document.replaceLine(0, with: "{}")
            #expect(document.lines?.isComplete == false)
            let error: (any Error)? = await withCheckedContinuation { done in
                document.autosave(withImplicitCancellability: false) { done.resume(returning: $0) }
            }
            #expect(error == nil)
            #expect(!document.hasUnautosavedChanges)
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == Self.expected(changing: 0, to: "{}"))
        }

        @Test func savingAsMapsTheNewFile() async throws {
            let document = try open()
            scanned(document)
            let old = document.fileURL!
            document.replaceLine(4, with: "{}")
            let new = folder.appending(path: "copy.jsonl")
            #expect(await save(document, to: new, for: .saveAsOperation) == nil)
            #expect(document.fileURL == new)
            #expect(!document.hasUnautosavedChanges)
            #expect(document.lineEdits.isEmpty)
            #expect(document.lines?.text(ofLine: 4) == "{}")
            #expect(try String(contentsOf: new, encoding: .utf8) == Self.expected(changing: 4, to: "{}"))
            #expect(try String(contentsOf: old, encoding: .utf8) == Self.contents)
            // The new file is the one mapped: a change there is seen in the next save.
            document.replaceLine(5, with: "[]")
            await saved(document)
            #expect(try String(contentsOf: new, encoding: .utf8).split(separator: "\n")[4] == "{}")
        }

        @Test func savingACopyLeavesTheDocumentAsItWas() async throws {
            let document = try open()
            scanned(document)
            let lines = document.lines!.file.id
            document.replaceLine(4, with: "{}")
            let copy = folder.appending(path: "copy.jsonl")
            #expect(await save(document, to: copy, for: .saveToOperation) == nil)
            #expect(try String(contentsOf: copy, encoding: .utf8) == Self.expected(changing: 4, to: "{}"))
            #expect(document.lines?.file.id == lines)
            #expect(document.lineEdits.changedLines == [4])
            #expect(document.hasUnautosavedChanges)
        }

        @Test func aWriteOnTheMainThreadNeverTakesAnotherSavesSnapshot() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(1, with: "{}")
            let copy = folder.appending(path: "copy.jsonl")
            var copyError: (any Error)?
            var copied = false
            document.save(to: copy, ofType: "public.data", for: .saveToOperation) { copyError = $0; copied = true }
            document.replaceLine(2, with: "[]")
            // As Duplicate writes, on the main thread, to another place: with what the document holds now, never with
            // the snapshot of a save under way in the same way.
            let duplicate = folder.appending(path: "duplicate.jsonl")
            try document.writeSafely(to: duplicate, ofType: "public.data", for: .saveToOperation)
            #expect(try String(contentsOf: duplicate, encoding: .utf8) == Self.expected([1: "{}", 2: "[]"]))
            #expect(await waitUntil { copied })
            #expect(copyError == nil)
            #expect(try String(contentsOf: copy, encoding: .utf8) == Self.expected(changing: 1, to: "{}"))
        }

        @Test func aFailedSaveKeepsTheChangesAndTheNextOneWorks() async throws {
            let document = try open()
            scanned(document)
            let lines = document.lines!.file.id
            document.replaceLine(4, with: "{}")
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            await saved(document)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            guard case .saveFailed = document.problem else { Issue.record("expected a failed save"); return }
            #expect(document.lines?.file.id == lines)
            #expect(document.lineEdits.changedLines == [4])
            #expect(document.hasUnautosavedChanges)
            document.retrySave()
            #expect(await waitUntil { !document.hasUnautosavedChanges })
            #expect(document.problem == nil)
            #expect(document.lines?.text(ofLine: 4) == "{}")
        }

        @Test func emptyingALastLineWithoutABreakSavesAnEmptyLine() async throws {
            let text = String(Self.contents.dropLast())
            let document = try open(text)
            scanned(document)
            let last = Self.recordCount - 1
            document.replaceLine(last, with: "")
            #expect(document.lineEdits.replacement(ofLine: last) == "")
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            // Saved with the file's line ending, as without one it would be no line at all.
            #expect(document.lines?.count == Self.recordCount)
            #expect(document.lines?.text(ofLine: last) == "")
            #expect(document.lineEdits.isEmpty)
            let written = try String(contentsOf: try #require(document.fileURL), encoding: .utf8)
            #expect(written == String(text.dropLast(Self.record(last).utf8.count)) + "\n")
            document.replaceLine(last, with: "{\"x\":1}")
            await saved(document)
            #expect(document.lines?.count == Self.recordCount)
            #expect(document.lines?.text(ofLine: last) == "{\"x\":1}")
        }

        @Test func aLineOfAnotherFileKeepsItsEndingAndGoesBack() throws {
            let document = try open()
            scanned(document)
            let lines = try #require(document.lines)
            var other = LineList(file: try LineFile(data: Data("{\"a\":1}\r\n{\"b\":1}\n{\"z\":1}".utf8)))
            other.scanAll()
            let all = LineEdits.lines(of: other, replacing: lines)
            document.setLineEdits(all)
            // Its CRLF ending keeps a carriage return typed at the end.
            document.replaceLine(0, with: "{\"a\":2}\r")
            #expect(document.lineEdits.replacement(ofLine: 0) == "{\"a\":2}\r")
            // Typed back, it is that file's line again.
            document.replaceLine(0, with: "{\"a\":1}")
            #expect(document.lineEdits == all)
            // Its last line has no line break: it may be emptied, as the file's own last line may.
            document.replaceLine(2, with: "")
            #expect(document.lineEdits.replacement(ofLine: 2) == "")
            #expect(document.lineEdits.count(in: lines) == 3)
        }

        @Test func anEmptiedLastLineWithoutABreakChangedBackDuringTheSaveIsSavedAgain() async throws {
            let document = try open(String(Self.contents.dropLast()))
            scanned(document)
            let last = Self.recordCount - 1
            let original = document.lines!.text(ofLine: last)
            document.replaceLine(last, with: "")
            var once = true
            // Changed back while the snapshot is taken: the save writes an empty line, so the change is left to save.
            document.expandedLinesSource = {
                if once { once = false; document.replaceLine(last, with: original) }
                return [:]
            }
            await saved(document)
            #expect(document.lines?.count == Self.recordCount)
            #expect(document.lines?.text(ofLine: last) == "")
            #expect(document.lineEdits.replacement(ofLine: last) == original)
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            #expect(document.lines?.count == Self.recordCount)
            #expect(document.lines?.text(ofLine: last) == original)
            #expect(document.lineEdits.isEmpty)
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func anEmptiedRecordOnALastLineWithoutABreakIsSavedAsAnEmptyLine() async throws {
            let document = try open(String(Self.contents.dropLast()))
            scanned(document)
            let last = Self.recordCount - 1
            var expanded = [last: ""]
            document.expandedLinesSource = { expanded }
            document.textDidChange()   // every character of the expanded record deleted
            await saved(document)
            // Saved with the file's line ending, so it is still a line.
            #expect(document.lines?.count == Self.recordCount)
            #expect(document.lines?.text(ofLine: last) == "")
            expanded = [last: "{\"x\":1}"]
            document.textDidChange()
            await saved(document)
            #expect(document.lines?.text(ofLine: last) == "{\"x\":1}")
            #expect(document.lines?.count == Self.recordCount)
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func aCarriageReturnAtTheEndOfALineIsKeptOnlyWhereItReadsBack() async throws {
            // Line 0 ends in CRLF, line 1 in LF, and the last line has no line break.
            let document = try open("{\"a\":0}\r\n" + Self.contents + "{\"z\":0}")
            scanned(document)
            let last = Self.recordCount + 1
            document.replaceLine(0, with: "{\"a\":1}\r")
            document.replaceLine(1, with: "{\"b\":1}\r\r")
            document.replaceLine(last, with: "{\"z\":1}\r")
            #expect(document.lineEdits.replacement(ofLine: 0) == "{\"a\":1}\r")
            // Before a bare line feed it would read back as part of a CRLF ending: it goes.
            #expect(document.lineEdits.replacement(ofLine: 1) == "{\"b\":1}")
            #expect(document.lineEdits.replacement(ofLine: last) == "{\"z\":1}\r")
            await saved(document)
            let text = try String(contentsOf: document.fileURL!, encoding: .utf8)
            #expect(text.hasPrefix("{\"a\":1}\r\r\n{\"b\":1}\n"))
            #expect(text.hasSuffix("\n{\"z\":1}\r"))
            #expect(document.lines?.text(ofLine: 0) == "{\"a\":1}\r")
            #expect(document.lines?.text(ofLine: last) == "{\"z\":1}\r")
        }

        @Test func leavingLineModeWaitsForChangesToBeSaved() async throws {
            let document = try open()
            scanned(document)
            document.replaceLine(3, with: "{}")
            #expect(try !document.leaveLineMode())
            #expect(document.isLineMode)
            await saved(document)
            #expect(try document.leaveLineMode())
            #expect(!document.isLineMode)
            #expect(document.text == Self.expected(changing: 3, to: "{}"))
        }

        @Test func keepingMineLeavesTheDocumentEditedUntilASaveWorks() async throws {
            let document = try open()
            scanned(document)
            let original = document.lines!.text(ofLine: 3)
            document.replaceLine(3, with: "{}")
            try await Task.sleep(for: .milliseconds(20))
            try Data((Self.contents + "{\"new\":1}\n").utf8).write(to: document.fileURL!)
            document.checkDisk()
            #expect(document.problem == .changedOnDisk)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            document.keepMine()
            #expect(await waitUntil { if case .saveFailed = document.problem { true } else { false } })
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            // Undone, the changes are gone, but the disk holds the other program's text, not the lines mapped.
            document.replaceLine(3, with: original)
            #expect(document.lineEdits.isEmpty)
            #expect(document.hasUnautosavedChanges)
            await saved(document)
            #expect(!document.hasUnautosavedChanges)
            #expect(try String(contentsOf: document.fileURL!, encoding: .utf8) == Self.contents)
            // Once a save has worked, undoing every change clears Edited again.
            document.replaceLine(4, with: "{}")
            document.replaceLine(4, with: document.lines!.text(ofLine: 4))
            #expect(!document.hasUnautosavedChanges)
        }

        @Test func aCancelledSaveIsNotAFailure() {
            #expect(Document.problem(afterSaving: CocoaError(.userCancelled)) == nil)
            #expect(Document.problem(afterSaving: CocoaError(.fileWriteNoPermission)) != nil)
        }

        @Test func copyingTheDataWritesTheChanges() throws {
            let document = try open()
            document.replaceLine(2, with: "{}")
            let data = try document.data(ofType: "public.data")
            #expect(String(decoding: data, as: UTF8.self) == Self.expected(changing: 2, to: "{}"))
            #expect(document.hasUnautosavedChanges)
        }

        @Test func aChangeOnDiskRemapsTheFile() async throws {
            let document = try open()
            scanned(document)
            try await Task.sleep(for: .milliseconds(20))
            try Data((Self.contents + "{\"new\":1}\n").utf8).write(to: document.fileURL!)
            document.checkDisk()
            #expect(document.isLineMode)
            var lines = try #require(document.lines)
            lines.scanAll()
            #expect(lines.count == Self.recordCount + 1)
        }

        func waitUntil(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<500 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return condition()
        }
    }
}
