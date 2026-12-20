import Foundation
import JSONBundle
import PlainviewKit
import Testing
@testable import YAMLBundle

private let yaml = YAMLLanguage()

private func format(_ text: String) throws -> String {
    try #require(yaml.formatter).format(text, options: FormatOptions(tabWidth: 4))
}

private func run(_ id: String, _ text: String) throws -> BundleCommand.Result {
    try #require(yaml.commands.first { $0.id == id }).run(text, FormatOptions(tabWidth: 2))
}

private func sort(_ text: String) throws -> String {
    guard case .replace(let sorted) = try run("yaml.sortKeys", text) else { throw CancellationError() }
    return sorted
}

private func json(_ text: String) throws -> String {
    guard case .newDraft(let json, "json", _) = try run("yaml.toJSON", text) else { throw CancellationError() }
    return json.filter { !$0.isWhitespace }
}

private func problems(_ text: String) -> [Diagnostic] { yaml.validator?.validate(text) ?? [] }

// MARK: Format

@Test func formatFixesIndentationAndSpacing() throws {
    #expect(try format("""
        # top
        zeta:   1   # kept
        list:
        - 1
        -   k :  v  \u{20}
            # about m
            m:  |  # header
                   text
                     more
              # odd


        flow: [1,
         2, # two
            {b: 1,  a: 2}
         ]
        wrapped: one
            two
        """) == """
        # top
        zeta: 1   # kept
        list:
          - 1
          - k: v
            # about m
            m: |  # header
              text
                more
            # odd


        flow: [1,
          2, # two
          {b: 1,  a: 2}
        ]
        wrapped: one
          two
        """)
}

@Test func formatKeepsWhatItShould() throws {
    for text in [
        "", "\n", "# only\n", "a\n", "a: 1", "---\na: 1\n...\n---\n- b\n", "%YAML 1.1\n---\na: 1\n", "a: |2\n    x\n   y\n",
        "a: |+\n  x\n\n\nb: 1\n", "&k a: &v 1\nb: *v\n",
        "? - a\n: - b\n", "- - 1\n  - 2\n", "a: 'x # y'\nb: \"c: d\"\n", "é: 😀 # ü\n",
    ] {
        #expect(try format(text) == text)
    }
    // Without the space, this colon would belong to the alias.
    #expect(try format("- &x a\n- *x : 1\n") == "- &x a\n- *x : 1\n")
}

@Test(arguments: [
    ("a:\n\t- 1", 3, "tabs"), ("a: b: c", 4, "colon"), ("a: \"x", 3, "closing quote"), ("[1, 2", 4, "comma"),
    ("- 1\na: 2", 4, "list item"), ("a: @x", 3, "quotes"), ("a: *x", 3, "anchor"), ("b: 1\n\"b\": 2", 5, "Duplicate"),
    ("😀: \"\\q\"", 5, "escape"), ("a: \u{1B}", 3, "control"),
])
func reportsProblems(text: String, location: Int, word: String) throws {
    let found = problems(text)
    #expect(found.count == 1)
    #expect(found.first?.severity == .error)
    #expect(found.first?.range.location == location)
    #expect(found.first?.message.contains(word) == true, "\(found.first?.message ?? "")")
    #expect(throws: Diagnostic.self) { try format(text) }
    for command in yaml.commands { #expect(throws: Diagnostic.self) { try command.run(text, FormatOptions()) } }
}

@Test func validTextHasNoProblems() {
    for text in ["", " \n", "# c", "a: 1\nb: 1", "1: a\n\"1\": b", "x: &a {p: 1}\ny:\n  <<: *a\n  <<: *a\n", "a\n---\na"] {
        #expect(problems(text).isEmpty, "\(text)")
    }
}

@Test func veryDeepNestingIsAnErrorNotACrash() {
    #expect(problems(String(repeating: "[", count: 100_000)).count == 1)
    let deep = { String(repeating: "[", count: $0) + String(repeating: "]", count: $0) }
    #expect(problems(deep(501)).first?.message.contains("500") == true)
    #expect(problems(deep(499)).isEmpty)
    #expect(throws: Never.self) { try format(deep(499)) }
    for command in yaml.commands { #expect(throws: Never.self) { try command.run(deep(499), FormatOptions()) } }
}

// MARK: Sort Keys

@Test func sortMovesCommentsWithTheirEntries() throws {
    #expect(try sort("""
        # File header

        # about b
        b: 1 # one

        # about a
        a:
          - z: 1
            # about y
            y: |
              text
            # end of item
          - 2
          # deeper
        # end of file
        """) == """
        # File header

        # about a
        a:
          - # about y
            y: |
              text
            z: 1
            # end of item
          - 2
          # deeper

        # about b
        b: 1 # one
        # end of file
        """)
    #expect(try sort("{b: 1, a: {d: x, c}}") == "{a: {c, d: x}, b: 1}")
}

@Test func sortRefusesWhenItIsNotSafe() throws {
    for text in [
        "b: &x 1\na: *x\n", "{b: 1, # one\n a: 2}\n", "? b\n: 1\n? a\n: 2\n",
        "c: &x 1\nb: *x\na: &x 2\n",
    ] {
        #expect(throws: Diagnostic.self, "\(text)") { try sort(text) }
    }
    // Nothing has to move here.
    for text in ["a: &x 1\nb: *x\n", "? a\n: 1\nb: 2\n", "{a: 1, # one\n  b: 2}\n"] { #expect(try sort(text) == text) }
}

// MARK: Convert to JSON

@Test func convertsValues() throws {
    #expect(try json("""
        t: [true, False, yes, ~, null, 2024-01-01]
        n: [1, +1, 007, 0x1F, 0o17, 1., .5, -1.50e+3, 12345678901234567890.10]
        s: ["1", '~', !!str 1, "é\\n\\u0001"]
        1: {}
        """) == """
        {"t":[true,false,"yes",null,null,"2024-01-01"],"n":[1,1,7,31,15,1.0,0.5,-1.50e3,12345678901234567890.10],\
        "s":["1","~","1","é\\n\\u0001"],"1":{}}
        """)
}

@Test func convertFollowsAliasesAndMerges() throws {
    #expect(try json("base: &b {x: 1, y: 2}\nuse:\n  y: 3\n  <<: *b\n") == #"{"base":{"x":1,"y":2},"use":{"y":3,"x":1}}"#)
    // An anchor name can be used again.
    #expect(try json("- &a 1\n- *a\n- &a 2\n- *a\n") == "[1,1,2,2]")
}

@Test func convertSaysWhenCommentsAreLost() throws {
    guard case .newDraft(_, _, let notice) = try run("yaml.toJSON", "a: 1 # c") else { return }
    #expect(notice != nil)
    guard case .newDraft(_, _, let none) = try run("yaml.toJSON", "a: '# c'") else { return }
    #expect(none == nil)
}

@Test func convertRefusesWhatJSONCannotHold() {
    var bomb = "a0: &a0 [1, 1]\n"
    for level in 1...40 { bomb += "a\(level): &a\(level) [*a\(level - 1), *a\(level - 1)]\n" }
    for text in ["a\n---\nb\n", "a: .inf", "a: !Ref b", "[a, b]: 1", "1: a\n\"1\": b", "a: &a [*a]", "a: !!int b", "", bomb] {
        #expect(throws: Diagnostic.self, "\(text.prefix(40))") { try run("yaml.toJSON", text) }
    }
}

// MARK: Coloring and collapsing

@Test func colorsAndFolds() throws {
    let text = "# c\nk: s\nn: 1\nl:\n- true\n- &a !t x\nb: |\n  text\n"
    let grammar = try #require(yaml.grammar)
    let tree = try #require(SyntaxTree.parse(text, grammar: grammar))
    var kinds: [String: TokenKind] = [:]
    for token in tree.tokens(in: NSRange(location: 0, length: text.utf16.count)) {
        kinds[(text as NSString).substring(with: token.range).trimmingCharacters(in: .whitespacesAndNewlines)] = token.kind
    }
    #expect(kinds == ["# c": .comment, "k": .key, "s": .string, "n": .key, "1": .number, "l": .key, "true": .literal,
                      "&a": .anchor, "!t": .tag, "x": .string, "b": .key, "|\n  text": .string])
    let folds = Fold.resolve(tree.foldRanges(), in: text, lines: LineIndex(text))
    #expect(folds.map(\.headerLine) == [3, 6])
    #expect((text as NSString).substring(with: folds[0].hiddenRange) == "- true\n- &a !t x\n")
}

/// The grammar's scanner once counted lines in 16 bits, and wrote past its buffer in deep files.
@Test func colorsVeryLongAndVeryDeepFiles() throws {
    let grammar = try #require(yaml.grammar)
    let long = String(repeating: "- a: 1\n  b: 2\n", count: 35_000)
    let tree = try #require(SyntaxTree.parse(long, grammar: grammar))
    #expect(Fold.resolve(tree.foldRanges(), in: long, lines: LineIndex(long)).count == 35_000)
    let deep = (0..<600).map { String(repeating: " ", count: $0) + "a:\n" }.joined()
    #expect(SyntaxTree.parse(deep, grammar: grammar) != nil)
}

/// The grammar's scanner once took this comment for the end of the string.
@Test func colorsACommentAfterABlockHeader() throws {
    let text = "a: | # c\n            text\nb: 1\n"
    let grammar = try #require(yaml.grammar)
    let tree = try #require(SyntaxTree.parse(text, grammar: grammar))
    func kinds(_ part: String) -> [TokenKind] {
        let range = (text as NSString).range(of: part)
        return tree.tokens(in: range).filter { NSIntersectionRange($0.range, range) == range }.map(\.kind)
    }
    #expect(kinds("# c").last == .comment)
    #expect(kinds("text") == [.string])
    #expect(kinds("b").last == .key)
}

// MARK: Random documents

/// Writes random YAML in a random but valid style.
private struct RandomYAML {
    func blanks(_ range: ClosedRange<Int> = 1...3) -> String { String(repeating: " ", count: .random(in: range)) }
    func comment() -> String { [" # c\(Int.random(in: 0...99))", "", "", "  "].randomElement()! }
    func commentLine(_ column: Int) -> String {
        Int.random(in: 0...5) > 0 ? "" : String(repeating: " ", count: Bool.random() ? column : .random(in: 0...column)) + "# l\(Int.random(in: 0...99))\n"
            + (Bool.random() ? "\n" : "")
    }

    func flow(_ depth: Int) -> String {
        switch depth > 2 ? 0 : Int.random(in: 0...3) {
        case 1: "[" + (0..<Int.random(in: 0...3)).map { _ in flow(depth + 1) }.joined(separator: [",", ", ", ",\n   "].randomElement()!) + "]"
        case 2: "{" + ["b", "a", "c"].shuffled().prefix(.random(in: 0...3)).map { "\($0): " + flow(depth + 1) }.joined(separator: ", ") + "}"
        default: ["1", "x", "\"q # r\"", "'s'", "\"two\n      lines\"", "~", "a-b"].randomElement()!
        }
    }

    /// A value after a key or dash, ending its line.
    func value(_ column: Int, _ depth: Int, inList: Bool) -> String {
        let child = column + .random(in: 1...5)
        let margin = String(repeating: " ", count: child)
        switch depth > 3 ? Int.random(in: 0...3) : Int.random(in: 0...7) {
        case 0: return comment() + "\n"
        case 1: return blanks() + flow(0) + comment() + "\n"
        case 2:
            let header = ["|", ">", "|-", "|+", ">+"].randomElement()! + [" # h", ""].randomElement()!
            let lines = (0..<Int.random(in: 1...3)).map { _ in margin + ["t", "  # no", "a: b", "- c"].randomElement()! + "\n" }
            let first = margin + "t\n"
            return blanks() + header + "\n" + first + lines.joined(separator: ["", "\n"].randomElement()!) + ["", "\n", "\n\n"].randomElement()!
        case 3: return blanks() + ["plain text", "http://x.y/z", "two\n\(margin)lines"].randomElement()! + comment() + "\n"
        case 4, 5: return comment() + "\n" + commentLine(child) + margin + mapping(child, depth + 1)
        case 6 where inList:
            let gap = Int.random(in: 1...4)
            return String(repeating: " ", count: gap) + mapping(column + 1 + gap, depth + 1)
        default:
            let column = inList ? child : column + .random(in: 0...3)
            return comment() + "\n" + commentLine(column) + String(repeating: " ", count: column) + sequence(column, depth + 1)
        }
    }

    /// Both expect the first entry's indentation to be written already.
    func mapping(_ column: Int, _ depth: Int) -> String {
        let keys = ["b", "a", "\"k y\"", "d e", "1", "c"].shuffled().prefix(.random(in: 1...4))
        return keys.enumerated().map { index, key in
            (index == 0 ? "" : commentLine(column) + String(repeating: " ", count: column))
                + key + ["", "", " "].randomElement()! + ":" + value(column, depth, inList: false)
        }.joined()
    }

    func sequence(_ column: Int, _ depth: Int) -> String {
        (0..<Int.random(in: 1...3)).map { index in
            (index == 0 ? "" : commentLine(column) + String(repeating: " ", count: column)) + "-" + value(column, depth, inList: true)
        }.joined()
    }

    func document() -> String {
        commentLine(0) + (Bool.random() ? mapping(0, 0) : sequence(0, 0)) + commentLine(0)
    }
}

@Test func formattingAndSortingRandomDocumentsIsSafeAndStable() throws {
    var checked = 0
    for _ in 0..<1000 {
        let text = RandomYAML().document()
        guard problems(text).isEmpty else { continue }
        checked += 1
        // Both check their own result against the original and throw if anything differs.
        do {
            let formatted = try format(text)
            #expect(try format(formatted) == formatted, "\(text)")
            // Blank lines after a string that keeps them belong to it, so moving entries can be unsafe.
            guard let sorted = try? sort(text) else {
                #expect(text.contains("+"), "\(text)")
                continue
            }
            #expect(try sort(sorted) == sorted, "\(text)")
            #expect(try format(sorted) == sorted, "\(text)")
        } catch { Issue.record("\(error)\n\(text)"); return }
    }
    #expect(checked > 600, "\(checked)")
}

@Test func roundTripsThroughYAML() throws {
    let toYAML = try #require(JSONLanguage().commands.first { $0.id == "json.toYAML" })
    func random(_ depth: Int) -> String {
        switch depth > 3 ? 0 : Int.random(in: 0...2) {
        case 1: return "[" + (0..<Int.random(in: 0...3)).map { _ in random(depth + 1) }.joined(separator: ",") + "]"
        case 2: return "{" + ["\"a\"", "\"1\"", "\"null\"", "\"é:\"", "\"\""].shuffled().prefix(.random(in: 0...4))
            .map { $0 + ":" + random(depth + 1) }.joined(separator: ",") + "}"
        default: return ["1", "-0.50", "1e5", "true", "null", "\"yes\"", "\"#x\"", "\"-\"", "\"a\\nb\"", "\"0x1\"", "\"😀\""].randomElement()!
        }
    }
    for _ in 0..<1000 {
        let original = random(0)
        guard case .newDraft(let text, _, _) = try toYAML.run(original, FormatOptions()) else { return }
        #expect(try json(text) == original)
        #expect(try format(text) == text)
    }
}

/// Edits usually break the text, and undoing them repairs it. Both must look like a fresh parse.
@Test func reparsingAfterEditsMatchesAFreshParse() throws {
    let grammar = try #require(yaml.grammar)
    for _ in 0..<300 {
        let original = RandomYAML().document()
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
            let inserted = ["", ": ", "\"", "1", "\n  ", "\n", "é", "- "].randomElement()!
            undo.append((NSRange(location: start, length: inserted.utf16.count), text.substring(with: range)))
            try replace(range, with: inserted)
        }
        for step in undo.reversed() { try replace(step.range, with: step.text) }
    }
}
