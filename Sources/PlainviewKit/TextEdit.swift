import Foundation

public enum TextEdit {
    /// Narrows a reported edit to the characters that really changed.
    /// AppKit often reports the whole paragraph. `editedRange` is in the new text.
    public static func exactRange(old: NSString, new: NSString, editedRange: NSRange, delta: Int) -> NSRange {
        var start = editedRange.location
        var newEnd = NSMaxRange(editedRange)
        var oldEnd = newEnd - delta
        while start < newEnd, start < oldEnd, old.character(at: start) == new.character(at: start) {
            start += 1
        }
        while newEnd > start, oldEnd > start, old.character(at: oldEnd - 1) == new.character(at: newEnd - 1) {
            newEnd -= 1
            oldEnd -= 1
        }
        return NSRange(location: start, length: newEnd - start)
    }
}
