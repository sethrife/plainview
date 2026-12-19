import Foundation
import Testing
import PlainviewKit

private func exact(_ old: String, _ new: String) -> NSRange {
    let length = new.utf16.count
    return TextEdit.exactRange(old: old as NSString, new: new as NSString,
                               editedRange: NSRange(location: 0, length: length), delta: length - old.utf16.count)
}

@Test func narrowsParagraphEditsToTheChange() {
    #expect(exact("ab{\n", "ab{ \n") == NSRange(location: 3, length: 1))
    #expect(exact("ab{\nc", "ab{c") == NSRange(location: 3, length: 0))
    #expect(exact("abc", "axc") == NSRange(location: 1, length: 1))
    #expect(exact("", "abc") == NSRange(location: 0, length: 3))
    #expect(exact("abc", "") == NSRange(location: 0, length: 0))
}

@Test func unchangedTextGivesAnEmptyRange() {
    #expect(exact("abc", "abc").length == 0)
}
