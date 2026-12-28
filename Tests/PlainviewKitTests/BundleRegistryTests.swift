import Foundation
import Testing
import PlainviewKit

private struct Minimal: LanguageBundle {
    let info = BundleInfo(id: "x", name: "X", fileExtensions: ["x", "xx"])
    let grammar: Grammar? = nil
    let formatter: (any TextFormatter)? = nil
    let validator: (any TextValidator)? = nil
    let commands: [BundleCommand] = []
}

@Test func registryMatchesExtensionsIgnoringCase() {
    let registry = BundleRegistry([Minimal()])
    #expect(registry.bundle(forExtension: "XX")?.info.id == "x")
    #expect(registry.bundle(forExtension: "txt") == nil)
    #expect(registry.bundle(forExtension: "") == nil)
    #expect(registry.bundle(id: "x")?.info.name == "X")
}

@Test func bundlesHaveNoRecordExpanderByDefault() {
    #expect(Minimal().recordExpander == nil)
}

private struct PlainBundle: LanguageBundle {
    let info = BundleInfo(id: "plain-test", name: "Plain", fileExtensions: ["pt"])
    let grammar: Grammar? = nil
    let formatter: (any TextFormatter)? = nil
    let validator: (any TextValidator)? = nil
    let commands: [BundleCommand] = []
}

private struct LineExpander: RecordExpander {
    func expand(_ line: String, options: FormatOptions) throws -> String { "[" + line + "]" }
    func collapse(_ text: String) throws -> String { String(text.dropFirst().dropLast()) }
    func validate(_ text: String) -> [Diagnostic] { text.isEmpty ? [Diagnostic(range: NSRange(), message: "empty")] : [] }
}

private struct AnyLineFinder: RecordFinder {
    var scans = false
    func recordStarts(in text: NSString, range: NSRange, limit: Int) -> [Int] { [range.location] }
    var rowScanner: (any RowScanner)? { scans ? WholeFileScanner() : nil }
}

/// Reads the whole file as one row.
private struct WholeFileScanner: RowScanner {
    func scanRows(in bytes: UnsafeRawBufferPointer, from start: Int, until stop: Int) -> RowScan {
        var scan = RowScan(start: start)
        scan.end = bytes.count
        return scan
    }
}

private struct RecordBundle: LanguageBundle {
    let info = BundleInfo(id: "record-test", name: "Records", fileExtensions: ["rt"])
    let grammar: Grammar? = nil
    let formatter: (any TextFormatter)? = nil
    let validator: (any TextValidator)? = nil
    let commands: [BundleCommand] = []
    var recordExpander: (any RecordExpander)? { LineExpander() }
    var finds: Bool
    var scans = false
    var recordFinder: (any RecordFinder)? { finds ? AnyLineFinder(scans: scans) : nil }
}

@Suite struct BundleDefaultsTests {
    @Test func newMembersDefaultToNothing() {
        let bundle = PlainBundle()
        #expect(bundle.recordFinder == nil)
        #expect(bundle.tokenizer == nil)
        #expect(bundle.separatorChoice == nil)
        #expect(!bundle.canUseRecordList)
    }

    @Test func onlyRecordsOnOneLineCanUseTheList() {
        #expect(RecordBundle(finds: false).canUseRecordList)
        #expect(!RecordBundle(finds: true).canUseRecordList)
    }

    @Test func recordsAcrossLinesCanUseTheListWithARowScanner() {
        #expect(RecordBundle(finds: true, scans: true).canUseRecordList)
    }

    @Test func expandersWithoutContextIgnoreIt() throws {
        let expander = LineExpander()
        let context = RecordContext(labels: ["a"], original: "x")
        #expect(expander.context(forHeader: "anything") == .none)
        #expect(try expander.expand("x", context: context, options: FormatOptions()) == "[x]")
        #expect(try expander.collapse("[x]", context: context) == "x")
        #expect(expander.validate("", context: context).count == 1)
    }

    @Test func aRowIsFormattedByCollapsingItUnlessTheBundleSaysOtherwise() throws {
        #expect(try LineExpander().formatRow("[x]") == "x")
    }

    @Test func tokensCanBeMadeOutsideTheKit() {
        let token = Token(range: NSRange(location: 1, length: 2), kind: .number)
        #expect(token.range.length == 2)
        #expect(token.kind == .number)
    }
}
