import Foundation
import Testing
import PlainviewKit
@testable import JSONBundle

private let json = JSONLanguage()

private func format(_ text: String, _ width: Int = 2) throws -> String {
    try #require(json.formatter).format(text, options: FormatOptions(tabWidth: width))
}

private func run(_ id: String, _ text: String) throws -> BundleCommand.Result {
    try #require(json.commands.first { $0.id == id }).run(text, FormatOptions(tabWidth: 2))
}

private func problems(_ text: String) -> [Diagnostic] { json.validator?.validate(text) ?? [] }

/// A random JSON document with random spacing, and the same document without any.
private func randomJSON(depth: Int = 0) -> String {
    func space() -> String { ["", " ", "\n", "\t ", "\r\n"].randomElement()! }
    let scalars = ["1", "-0", "1.50", "1E+9", "12345678901234567890.1", "true", "null", "\"\"", "\"a\\u00e9 \\\\ \\\"\"", "\"é😀, {\"", "\"\\ud800\""]
    let kind = depth > 4 ? 0 : Int.random(in: 0...2)
    switch kind {
    case 1:
        let items = (0..<Int.random(in: 0...4)).map { _ in space() + randomJSON(depth: depth + 1) + space() }
        return "[" + items.joined(separator: ",") + space() + "]"
    case 2:
        let items = (0..<Int.random(in: 0...4)).map { _ in
            space() + ["\"b\"", "\"a\"", "\"a\"", "\"\\u0061\"", "\"z y\""].randomElement()! + space() + ":" + space() + randomJSON(depth: depth + 1)
        }
        return "{" + items.joined(separator: ",") + space() + "}"
    default: return scalars.randomElement()!
    }
}

@Test func formatsWithTheTabWidth() throws {
    #expect(try format(#"{"b":[1,{}, []],"a":"x"}"#) == """
        {
          "b": [
            1,
            {},
            []
          ],
          "a": "x"
        }
        """)
    #expect(try format("[1]\n", 4) == "[\n    1\n]\n")
}

@Test func formattingKeepsTheDataAndIsStable() throws {
    for _ in 0..<2000 {
        let text = randomJSON()
        let compact = JSONWriter.minified(try JSONReader.read(text).value)
        let formatted = try format(text)
        #expect(JSONWriter.minified(try JSONReader.read(formatted).value) == compact)
        #expect(try format(formatted) == formatted)
        // Only spacing outside strings may differ.
        let strip: (String) -> String = { $0.filter { !$0.isWhitespace } }
        #expect(strip(formatted) == strip(text))
    }
}

@Test func exactNumbersAndDuplicateKeysSurvive() throws {
    let text = #"{"a":1.50,"a":12345678901234567890.1e+05}"#
    #expect(try run("json.minify", format(text)) == .replace(text))
}

@Test(arguments: [
    ("{\"a\" 1}", 5), ("{\"a\":1,}", 7), ("[1 2]", 3), ("[1,]", 3), ("{a:1}", 1), ("[01]", 1), ("[1.]", 3), ("[-]", 2),
    ("[tru]", 1), ("[\"a\\x\"]", 3), ("[\"a\nb\"]", 1), ("[1] 2", 4), ("[1", 1), ("// c\n1", 0), ("['a']", 1), ("[\"\\u12g4\"]", 2),
])
func reportsTheFirstError(text: String, location: Int) throws {
    let found = problems(text)
    #expect(found.count == 1)
    #expect(found.first?.severity == .error)
    #expect(found.first?.range.location == location, "\(text): \(found.first?.message ?? "")")
    #expect(throws: Diagnostic.self) { try format(text) }
    for command in json.commands { #expect(throws: Diagnostic.self) { try command.run(text, FormatOptions()) } }
}

@Test func acceptsAndRejectsTheSameTextAsFoundation() {
    let pieces = ["{", "}", "[", "]", ",", ":", "\"a\"", "\"b\"", "1", "-2.5e3", "true", "null", " ", "\n"]
    for _ in 0..<20000 {
        let text = (0..<Int.random(in: 1...9)).map { _ in pieces.randomElement()! }.joined()
        // Foundation accepts a trailing comma in arrays and objects. Strict JSON does not.
        if text.contains(/,\s*[\]\}]/) { continue }
        let valid = (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil
        let ours = (try? JSONReader.read(text)) != nil
        #expect(ours == valid, "\(text)")
    }
}

@Test func emptyDocumentsHaveNoProblems() { #expect(problems("").isEmpty && problems(" \n").isEmpty) }

@Test func warnsAboutDuplicateKeysEvenWhenEscaped() {
    let found = problems(#"{"a":1,"\u0061":2,"b":{"a":3}}"#)
    #expect(found.map(\.severity) == [.warning])
    #expect(found.first?.range == NSRange(location: 7, length: 8))
}

@Test func veryDeepNestingIsAnErrorNotACrash() throws {
    #expect(problems(String(repeating: "[", count: 100_000)).count == 1)
    let depth = JSONReader.maximumDepth
    let deepest = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    #expect(problems(deepest).isEmpty)
    #expect(try run("json.minify", format(deepest)) == .replace(deepest))
    for command in json.commands { #expect(throws: Never.self) { try command.run(deepest, FormatOptions()) } }
}

@Test func sortsKeysAtEveryLevelAndKeepsDuplicatesInOrder() throws {
    #expect(try run("json.sortKeys", #"{"b":{"d":1,"c":2},"a":1,"B":0,"a":2}"#) == .replace("""
        {
          "B": 0,
          "a": 1,
          "a": 2,
          "b": {
            "c": 2,
            "d": 1
          }
        }
        """))
}

@Test func convertsToYAML() throws {
    let text = #"{"name":"plain view","no":"yes","n":1.50,"list":[1,[2,"a: b"],{"k":[],"j":{"x":null}}],"e":"a\nb","empty":""}"#
    #expect(try run("json.toYAML", text) == .newDraft(text: """
        name: plain view
        "no": "yes"
        "n": 1.50
        list:
          - 1
          - - 2
            - "a: b"
          - k: []
            j:
              x: null
        e: "a\\nb"
        empty: ""

        """, bundleID: "yaml", notice: nil))
    #expect(throws: Diagnostic.self) { try run("json.toYAML", #"{"a":1,"a":2}"#) }
    #expect(throws: Diagnostic.self) { try run("json.toYAML", #"["\ud800"]"#) }
}

@Test func colorsTokens() throws {
    let text = #"{"k": ["s\n", 1, true]}"#
    let grammar = try #require(json.grammar)
    let tree = try #require(SyntaxTree.parse(text, grammar: grammar))
    var kinds: [String: TokenKind] = [:]
    for token in tree.tokens(in: NSRange(location: 0, length: text.utf16.count)) {
        kinds[(text as NSString).substring(with: token.range)] = token.kind
    }
    #expect(kinds == [#""k""#: .key, #""s\n""#: .string, #"\n"#: .escape, "1": .number, "true": .literal])
    #expect(tree.foldRanges().count == 2)
}

/// Edits usually break the text, and undoing them repairs it. Both must look like a fresh parse.
@Test func reparsingAfterEditsMatchesAFreshParse() throws {
    let grammar = try #require(json.grammar)
    for _ in 0..<300 {
        let original = randomJSON()
        let text = NSMutableString(string: original)
        var tree = try #require(SyntaxTree.parse(original, grammar: grammar))
        func replace(_ range: NSRange, with new: String) throws {
            text.replaceCharacters(in: range, with: new)
            let count = new.utf16.count
            tree = tree.edited(NSRange(location: range.location, length: count), delta: count - range.length)
            tree = try #require(SyntaxTree.parse(text as String, grammar: grammar, reusing: tree))
            let fresh = try #require(SyntaxTree.parse(text as String, grammar: grammar))
            let all = NSRange(location: 0, length: text.length)
            #expect(tree.tokens(in: all) == fresh.tokens(in: all), "\(text)")
            #expect(tree.foldRanges() == fresh.foldRanges(), "\(text)")
        }
        var undo: [(range: NSRange, text: String)] = []
        for _ in 0..<4 {
            let start = Int.random(in: 0...text.length)
            let range = NSRange(location: start, length: Int.random(in: 0...min(4, text.length - start)))
            let inserted = ["", "{", "\"", "1", "],", "\n", "é"].randomElement()!
            undo.append((NSRange(location: start, length: inserted.utf16.count), text.substring(with: range)))
            try replace(range, with: inserted)
        }
        for step in undo.reversed() { try replace(step.range, with: step.text) }
    }
}
