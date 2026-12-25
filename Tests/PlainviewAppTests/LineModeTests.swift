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
    }
}
