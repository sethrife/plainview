import Foundation
import Testing
@testable import CSVBundle
@testable import PlainviewKit

/// The record list's row mode with the CSV scanner: file lines through changes, saving and transforms, checked against
/// a fresh scan of what was written.
@Suite struct CSVRowModeTests {
    let scanner = CSVParser(separator: ",").rowScanner!

    func list(_ bytes: String, chunk: Int = LineFile.chunkSize) throws -> LineList {
        var list = LineList(file: try LineFile(data: Data(bytes.utf8)), scanner: scanner)
        while list.scan(next: chunk) {}
        return list
    }

    func rescan(_ url: URL) throws -> LineList {
        var list = LineList(file: try LineFile(data: Data(contentsOf: url)), scanner: scanner)
        list.scanAll()
        return list
    }

    func temporaryURL() -> URL { FileManager.default.temporaryDirectory.appending(path: "plainview-\(UUID().uuidString)") }

    /// One CSV row that the scanner reads as one, whose quotes all close: it never starts with a line break or ends
    /// in a carriage return.
    func closedRow(_ random: inout SeededGenerator) -> String {
        if Int.random(in: 0..<6, using: &random) == 0 { return "" }
        let fields = (0..<Int.random(in: 1...3, using: &random)).map { _ -> String in
            if Int.random(in: 0..<4, using: &random) == 0 {
                return ["a", "bc", "déf", "x y", "", "1"].randomElement(using: &random)!
            }
            var inside = ""
            for _ in 0..<Int.random(in: 0...3, using: &random) {
                inside += ["p", "\n", "\r\n", "\r", "\"\"", ",", "é"].randomElement(using: &random)!
            }
            return "\"" + inside + "\""
        }
        return fields.joined(separator: ",")
    }

    /// A file of rows, and random changes to it, with rows from `row`.
    func randomDocument(_ random: inout SeededGenerator,
                        row: (inout SeededGenerator) -> String) throws -> (bytes: String, list: LineList, edits: LineEdits) {
        var bytes = ""
        let rows = Int.random(in: 0..<10, using: &random)
        for index in 0..<rows {
            bytes += row(&random)
            if index + 1 < rows || Bool.random(using: &random) { bytes += ["\n", "\r\n", "\r"].randomElement(using: &random)! }
        }
        let list = try list(bytes, chunk: Int.random(in: 1...16, using: &random))
        var edits = LineEdits()
        for _ in 0..<Int.random(in: 0...6, using: &random) {
            let count = edits.count(in: list)
            switch Int.random(in: 0..<3, using: &random) {
            case 0 where count > 0:
                let line = Int.random(in: 0..<count, using: &random)
                edits.replace(line: line, with: row(&random), original: edits.original(ofLine: line, in: list),
                              mayHoldLineBreaks: true)
            case 1:
                let texts = (0..<Int.random(in: 1...3, using: &random)).map { _ in row(&random) }
                edits.insert(texts, at: Int.random(in: 0...count, using: &random), mayHoldLineBreaks: true)
            case 2 where count > 0:
                let start = Int.random(in: 0..<count, using: &random)
                edits.delete(start..<Int.random(in: start + 1...min(count, start + 3), using: &random))
            default: break
            }
        }
        return (bytes, list, edits)
    }

    /// The document's file lines, both ways, against the line breaks in its rows' text.
    func expectFileLines(_ document: LineDocument, _ context: Comment) {
        let texts = (0..<document.count).map { document.text(ofLine: $0) }
        var first = [0]   // the file line each row starts at, and last, the number of file lines
        for text in texts { first.append(first[first.count - 1] + 1 + LineBreakCount.in(text)) }
        let total = first[first.count - 1]
        #expect((0...texts.count + 2).map { document.fileLine(ofLine: $0) }
                == first + [total + 1, total + 2], context)
        let rows = (0..<total + 3).map { line in line >= total ? texts.count + line - total : first.lastIndex { $0 <= line }! }
        #expect((0..<total + 3).map { document.line(containingFileLine: $0) } == rows, context)
        let index = FileLineIndex(document)
        #expect((0...texts.count + 2).map { index.fileLine(ofLine: $0) } == first + [total + 1, total + 2], context)
        #expect((0..<total + 3).map { index.line(containingFileLine: $0) } == rows, context)
    }

    @Test func savingFindsTheRowsAFreshScanFinds() throws {
        var random = SeededGenerator(seed: 0xC5F0_2026)
        for round in 0..<1_000 {
            let (bytes, list, edits) = try randomDocument(&random, row: closedRow)
            let document = LineDocument(lines: list, edits: edits)
            let texts = (0..<document.count).map { document.text(ofLine: $0) }
            let context = Comment(rawValue: "round \(round): \(bytes.debugDescription) \(texts.debugDescription)")
            expectFileLines(document, context)
            let url = temporaryURL()
            defer { try? FileManager.default.removeItem(at: url) }
            let output = try LineFileWriter.write(list, edits: edits, to: url)
            let again = try rescan(url)
            #expect(output.starts == again.starts, context)
            #expect(output.spans == again.spans, context)
            #expect(output.endings == again.endings, context)
            #expect((0..<again.count).map { again.text(ofLine: $0) } == texts, context)
            // The saved list, read through changes that keep rows of the file before, as undo does.
            let saved = LineList(file: again.file, starts: output.starts, endings: output.endings,
                                 spans: output.spans ?? [], scanner: scanner)
            var undone = LineEdits.lines(of: list, replacing: saved)
            if saved.count > 0 { undone.delete(0..<1) }
            expectFileLines(LineDocument(lines: saved, edits: undone), context)
            if document.count > 0 {
                var back = LineEdits()
                back.insert(edits.taken(0..<document.count, in: list, maxTextLines: 0), at: saved.count / 2, in: saved)
                expectFileLines(LineDocument(lines: saved, edits: back), context)
            }
        }
    }

    func transformFindsTheRowsAFreshScanFinds(isBlank: @escaping @Sendable (String) -> Bool, seed: UInt64) throws {
        var random = SeededGenerator(seed: seed)
        for round in 0..<1_000 {
            let (bytes, list, edits) = try randomDocument(&random, row: closedRow)
            let document = LineDocument(lines: list, edits: edits)
            let texts = (0..<document.count).map { document.text(ofLine: $0) }.filter { !isBlank($0) }
            let url = temporaryURL()
            defer { try? FileManager.default.removeItem(at: url) }
            let output = try LineTransform.write(document, to: url, isBlank: isBlank) { $0 }
            let again = try rescan(url)
            let context = Comment(rawValue: "round \(round): \(bytes.debugDescription) \(texts.debugDescription)")
            #expect(output.starts == again.starts, context)
            #expect(output.spans == again.spans, context)
            #expect(output.endings == again.endings, context)
            #expect((0..<again.count).map { again.text(ofLine: $0) } == texts, context)
        }
    }

    @Test func formatFindsTheRowsAFreshScanFinds() throws {
        try transformFindsTheRowsAFreshScanFinds(isBlank: { $0.isEmpty }, seed: 0x7AB1)
    }

    /// Convert Separator keeps blank rows.
    @Test func convertingKeepsEmptyRowsAndFindsTheRowsAFreshScanFinds() throws {
        try transformFindsTheRowsAFreshScanFinds(isBlank: { _ in false }, seed: 0x7AB2)
    }

    @Test func convertingKeepsAnEmptyRowAfterALoneCR() throws {
        let list = try list("a\rb\n\nc\n")
        var edits = LineEdits()
        edits.delete(1..<2)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineTransform.write(LineDocument(lines: list, edits: edits), to: url, isBlank: { _ in false }) { $0 }
        let again = try rescan(url)
        #expect((0..<again.count).map { again.text(ofLine: $0) } == ["a", "", "c"])
        #expect(output.starts == again.starts)
    }
}

// MARK: Rows whose end depends on what follows them

extension CSVRowModeTests {
    @Test func aQuoteNeverClosedMakesAScanSayItsRowsDependOnWhatFollows() throws {
        func scan(_ text: String) -> RowScan {
            Data(text.utf8).withUnsafeBytes { scanner.scanRows(in: $0, from: 0, until: $0.count) }
        }
        #expect(!scan("a\n\"b\"\nc\n").readsPastEnds)
        #expect(scan("a\n\"b\nc\n").readsPastEnds)
        let pastTheLimit = "\"" + String(repeating: "\n", count: CSVParser.quotedLineLimit + 1) + "\"\n"
        #expect(scan(pastTheLimit).readsPastEnds)
        for chunk in [1, 3, LineFile.chunkSize] {
            #expect(try list("a\n\"b\nc\nd\n", chunk: chunk).readsPastEnds)
            #expect(try !list("a\n\"b\nc\"\nd\n", chunk: chunk).readsPastEnds)
        }
        let scanned = try list("\"b\nc\n")
        let made = LineList(file: scanned.file, starts: scanned.starts, endings: scanned.endings, spans: scanned.spans,
                            scanner: scanner, readsPastEnds: scanned.readsPastEnds)
        #expect(made.readsPastEnds)
    }

    /// `"abc` is never closed, so its row ends at its line; a quote saved after it closes it, and a scan of the saved
    /// file finds one row where the list had three.
    @Test func savingAfterAQuoteNeverClosedSaysToScanAgain() throws {
        let list = try list("\"abc\ndef\n")
        #expect(list.count == 2)
        var edits = LineEdits()
        edits.insert(["1,\"q\""], at: 2)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineFileWriter.write(list, edits: edits, to: url)
        #expect(output.needsRescan)
        #expect(output.starts != (try rescan(url)).starts)
    }

    @Test func savingARowThatIsNotOneClosedRowSaysToScanAgain() throws {
        let list = try list("a\nb\n")
        for (row, needsRescan) in [("\"x", true), ("p\nq", true), ("p\rq", true), ("\"p\nq\"", false), ("x\"y", false),
                                   ("", false)] {
            var edits = LineEdits()
            edits.insert([row], at: 1, mayHoldLineBreaks: true)
            let url = temporaryURL()
            defer { try? FileManager.default.removeItem(at: url) }
            let output = try LineFileWriter.write(list, edits: edits, to: url)
            #expect(output.needsRescan == needsRescan, "\(row.debugDescription)")
            if !needsRescan {
                let again = try rescan(url)
                #expect(output.starts == again.starts, "\(row.debugDescription)")
                #expect(output.spans == again.spans, "\(row.debugDescription)")
            }
        }
    }

    @Test func transformingToARowThatIsNotOneClosedRowSaysToScanAgain() throws {
        let list = try list("a\n\"b\nc\"\nd\n")
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try !LineTransform.write(LineDocument(lines: list), to: url) { $0 }.needsRescan)
        #expect(try LineTransform.write(LineDocument(lines: list), to: url) { $0 == "d" ? "\"d" : $0 }.needsRescan)
        #expect(try LineTransform.write(LineDocument(lines: list), to: url) { $0 == "a" ? "a\nz" : $0 }.needsRescan)
        // Rows of a list whose ends depend on what follows them, written as they are.
        #expect(try LineTransform.write(LineDocument(lines: try self.list("a\n\"b\nc\n")), to: url) { $0 }.needsRescan)
    }

    /// Rows that may hold quotes never closed: whenever a save or transform doesn't say to scan again, what it says it
    /// wrote is what a scan finds.
    @Test func unlessItSaysToScanAgainWhatWasWrittenIsWhatAScanFinds() throws {
        var random = SeededGenerator(seed: 0x0FE2_2026)
        func row(_ random: inout SeededGenerator) -> String {
            if Int.random(in: 0..<4, using: &random) > 0 { return closedRow(&random) }
            return (0..<Int.random(in: 1...4, using: &random))
                .map { _ in ["\"", "a", ",", "\"x\ny\"", "\"\"", "\"p\rq"].randomElement(using: &random)! }.joined()
        }
        var rescans = [0, 0], transformRescans = [0, 0]
        for round in 0..<1_500 {
            let (bytes, list, edits) = try randomDocument(&random, row: row)
            let document = LineDocument(lines: list, edits: edits)
            let context = Comment(rawValue: "round \(round): \(bytes.debugDescription)")
            let url = temporaryURL()
            defer { try? FileManager.default.removeItem(at: url) }
            for transform in [false, true] {
                let output = transform
                    ? try LineTransform.write(document, to: url, isBlank: { _ in false }) { $0 }
                    : try LineFileWriter.write(list, edits: edits, to: url)
                if transform { transformRescans[output.needsRescan ? 1 : 0] += 1 } else { rescans[output.needsRescan ? 1 : 0] += 1 }
                guard !output.needsRescan else { continue }
                let again = try rescan(url)
                #expect(output.starts == again.starts, context)
                #expect(output.spans == again.spans, context)
                #expect(output.endings == again.endings, context)
                #expect(!again.readsPastEnds, context)
            }
        }
        // Both kinds of save came up.
        #expect(rescans.allSatisfy { $0 > 100 } && transformRescans.allSatisfy { $0 > 100 },
                "\(rescans) \(transformRescans)")
    }
}

// MARK: Checking rows

extension CSVRowModeTests {
    /// Checking one row, as the app does for rows that change, finds what checking the whole document finds there.
    @Test func checkingOneRowFindsWhatTheWholeCheckFinds() throws {
        var random = SeededGenerator(seed: 0xC4EC_2026)
        func row(_ random: inout SeededGenerator) -> String {
            switch Int.random(in: 0..<5, using: &random) {
            case 0: return ""
            case 1: return ["a,\"b", "1", "\"x\"y,2", "a,b,c,d"].randomElement(using: &random)!
            default: return closedRow(&random)
            }
        }
        let expander = try #require(CSVLanguage.csv.recordExpander)
        let checker = LineChecker(expander: expander)
        for round in 0..<500 {
            let (bytes, list, edits) = try randomDocument(&random, row: row)
            let document = LineDocument(lines: list, edits: edits)
            let header = document.count > 0 ? expander.context(forHeader: document.text(ofLine: 0)) : .none
            let whole = checker.check(document, header: { _ in header })
            let index = FileLineIndex(document)
            let context = Comment(rawValue: "round \(round): \(bytes.debugDescription)")
            var found: [LineProblem] = []
            for line in 0..<document.count {
                let recordFollows = { (line + 1..<document.count).contains { !checker.isBlank(line: $0, of: document) } }
                let one = checker.problems(inLine: line, of: document, header: header, index: index,
                                           recordFollows: recordFollows)
                #expect(one == checker.problems(inLine: line, of: document, header: header, index: nil,
                                                recordFollows: recordFollows), context)
                found += one
            }
            #expect(found == whole.problems, context)
        }
    }

    /// Problems in changed rows name their file lines without walking the changes for each: checking many changed
    /// rows that each have a problem takes about as long as checking them without.
    @Test func checkingManyChangedRowsWithProblemsIsAboutAsFastAsWithout() throws {
        let bundle = CSVLanguage.csv
        let list = try list("a,b,c\r\n1,2,3\r\n")
        let expander = try #require(bundle.recordExpander)
        let checker = LineChecker(expander: expander)
        let row = "1,\"multi\r\nline value here\",xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
        // A change of its own for every row.
        func document(_ text: String) -> LineDocument {
            var edits = LineEdits()
            edits.insert(Array(repeating: text, count: 5_000), at: 1, mayHoldLineBreaks: true)
            return LineDocument(lines: list, edits: edits)
        }
        let withProblems = document(row + ",extra"), without = document(row)
        let header: (LineDocument) -> RecordContext = { expander.context(forHeader: $0.text(ofLine: 0)) }
        let clock = ContinuousClock()
        var result = LineChecker.Result()
        func time(_ document: LineDocument) -> Duration {
            (0..<3).map { _ in clock.measure { result = checker.check(document, header: header) } }.min()!
        }
        _ = time(without)   // warm up
        let base = time(without)
        let slow = time(withProblems)
        #expect(result.problems.count == LineChecker.maxEach)
        #expect(result.problems.last?.diagnostic.message == "Line \(1 + 2 * 999 + 1): Row has 4 fields; the header has 3.")
        #expect(slow / base < 3, "with problems \(slow), without \(base)")
    }
}

// MARK: Rows of a list scanned with another scanner

extension CSVRowModeTests {
    /// Rows scanned with a semicolon where `x,"a` and `b"` are two rows read as one with a comma: copied into a comma
    /// document, a save or a transform must say to scan again rather than trust the old rows.
    @Test func rowsOfAListWithAnotherScannerSayToScanAgain() throws {
        let semicolon = CSVParser(separator: ";").rowScanner!
        var old = LineList(file: try LineFile(data: Data("x,\"a\nb\"\n".utf8)), scanner: semicolon)
        old.scanAll()
        #expect(old.count == 2 && !old.readsPastEnds)
        let base = try list("h\n")
        var edits = LineEdits()
        edits.insert(LineEdits().taken(0..<2, in: old, maxTextLines: 0), at: 1, in: base)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineFileWriter.write(base, edits: edits, to: url)
        let again = try rescan(url)
        #expect(again.count == 2)
        #expect(output.needsRescan)

        let transformed = try LineTransform.write(LineDocument(lines: base, edits: edits), to: url,
                                                  isBlank: { _ in false }) { $0 }
        let rescanned = try rescan(url)
        #expect(transformed.needsRescan || (transformed.starts == rescanned.starts && transformed.spans == rescanned.spans))
    }

    /// Converting from comma to semicolon: `a;"x` and `y"` read as two rows with a comma, as one with a semicolon,
    /// which the new rows are found with, so nothing needs scanning again and the spans are a fresh scan's.
    @Test func convertingFindsTheNewRowsWithTheNewScanner() throws {
        let semicolon = CSVParser(separator: ";").rowScanner!
        let old = try list("h,i\na,\"x\ny\"\nb,c\n")
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineTransform.write(LineDocument(lines: old), to: url, isBlank: { _ in false },
                                             scanner: semicolon) { try CSVLanguage.csv.convertingRow($0, to: ";") }
        var again = LineList(file: try LineFile(data: Data(contentsOf: url)), scanner: semicolon)
        again.scanAll()
        #expect((0..<again.count).map { again.text(ofLine: $0) } == ["h;i", "a;\"x\ny\"", "b;c"])
        #expect(!output.needsRescan)
        #expect(output.starts == again.starts && output.spans == again.spans)
    }

    /// A row the change leaves as it was keeps its list's spans only when its list finds rows as the new scanner
    /// does: `a,"x` and `y"` are one row with a comma, two with a semicolon.
    @Test func aRowLeftAsItWasIsReadWithTheNewScanner() throws {
        let semicolon = CSVParser(separator: ";").rowScanner!
        let old = try list("a,\"x\ny\"\n")
        #expect(old.count == 1)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineTransform.write(LineDocument(lines: old), to: url, isBlank: { _ in false },
                                             scanner: semicolon) { $0 }
        var again = LineList(file: try LineFile(data: Data(contentsOf: url)), scanner: semicolon)
        again.scanAll()
        #expect(again.count == 2)
        #expect(output.needsRescan || (output.starts == again.starts && output.spans == again.spans))
    }

    /// A list without a scanner counts as another scanner too.
    @Test func rowsOfAListWithoutAScannerSayToScanAgain() throws {
        var old = LineList(file: try LineFile(data: Data("\"a\nb\"\n".utf8)))
        old.scanAll()
        let base = try list("h\n")
        var edits = LineEdits()
        edits.insert(LineEdits().taken(0..<2, in: old, maxTextLines: 0), at: 1, in: base)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try LineFileWriter.write(base, edits: edits, to: url).needsRescan)
    }

    /// Rows of an equal scanner's list are trusted as before.
    @Test func rowsOfAListWithAnEqualScannerAreTrusted() throws {
        let old = try list("1,\"a\nb\"\n2\n")
        let base = try list("h\n")
        var edits = LineEdits()
        edits.insert(LineEdits().taken(0..<2, in: old, maxTextLines: 0), at: 1, in: base)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try LineFileWriter.write(base, edits: edits, to: url)
        #expect(!output.needsRescan)
        let again = try rescan(url)
        #expect(output.starts == again.starts && output.spans == again.spans)
    }
}
