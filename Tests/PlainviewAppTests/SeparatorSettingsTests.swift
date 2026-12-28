import Foundation
import Testing
@testable import PlainviewApp

/// When a file's separator settings are written to it (`FileSeparatorSettings`): never one text's separator with another
/// text.
@Suite final class SeparatorSettingsTests {
    let url = FileManager.default.temporaryDirectory.appending(path: "plainview-files-\(UUID().uuidString).csv")
    let settings = FileSeparatorSettings()

    init() throws { try Data("a;b\n".utf8).write(to: url) }
    deinit { try? FileManager.default.removeItem(at: url) }

    var kept: SeparatorSettings? { SeparatorSettings.read(from: url) }

    @Test func defaultsAreKeptByRemovingWhatWasKept() {
        SeparatorSettings(separator: ";").write(to: url)
        #expect(kept == SeparatorSettings(separator: ";"))
        SeparatorSettings().write(to: url)
        #expect(kept == nil)
    }

    @Test func aSeparatorThatCannotSplitFieldsIsDropped() {
        SeparatorSettings(separator: "\"", firstRowIsHeader: false).write(to: url)
        #expect(kept == SeparatorSettings(separator: nil, firstRowIsHeader: false))
    }

    @Test func settingsWrittenWhileOthersWaitKeepTheSeparatorOnDisk() {
        settings.change { $0.separator = ";" }
        settings.writeNow(settings.value, to: url)
        // Converted to tabs, not saved yet; then the header is turned off, which is written at once.
        settings.awaitSave(changingFrom: settings.change { $0.separator = "\t" }.before)
        settings.writeNow(settings.change { $0.firstRowIsHeader = false }.after, to: url)
        #expect(kept == SeparatorSettings(separator: ";", firstRowIsHeader: false))
        settings.linesSaved(to: url, readWith: settings.value, awaiting: settings.awaitedVersion, isCopy: false)
        #expect(kept == SeparatorSettings(separator: "\t", firstRowIsHeader: false))
        #expect(settings.awaitedVersion == nil)
    }

    @Test func aChangeDuringASaveWaitsForTheNext() {
        settings.awaitSave(changingFrom: settings.change { $0.separator = ";" }.before)
        let (taken, version) = (settings.value, settings.awaitedVersion)
        settings.awaitSave(changingFrom: settings.change { $0.separator = "|" }.before)
        settings.linesSaved(to: url, readWith: taken, awaiting: version, isCopy: false)
        #expect(kept?.separator == ";")
        #expect(settings.awaitedVersion != nil)
        // Written at once meanwhile: with the separator of the text now on disk.
        settings.writeNow(settings.change { $0.firstRowIsHeader = false }.after, to: url)
        #expect(kept == SeparatorSettings(separator: ";", firstRowIsHeader: false))
    }

    @Test func aCopyLeavesSettingsWaiting() {
        settings.awaitSave(changingFrom: settings.change { $0.separator = ";" }.before)
        settings.linesSaved(to: url, readWith: settings.value, awaiting: settings.awaitedVersion, isCopy: true)
        #expect(kept?.separator == ";")
        #expect(settings.awaitedVersion != nil)
        settings.textSaved(to: url, isCopy: true)
        #expect(settings.awaitedVersion != nil)
        settings.textSaved(to: url, isCopy: false)
        #expect(settings.awaitedVersion == nil)
    }

    @Test func savedDefaultsThatWaitedReplaceWhatTheFileKept() {
        SeparatorSettings(separator: ";").write(to: url)
        settings.change { $0.separator = ";" }
        settings.awaitSave(changingFrom: settings.change { $0.separator = nil }.before)
        settings.textSaved(to: url, isCopy: false)
        #expect(kept == nil)
    }

    @Test func aDocumentWithoutAFileWritesNothing() {
        settings.writeNow(SeparatorSettings(separator: ";"), to: nil)
        #expect(kept == nil)
    }
}

@MainActor @Test func otherInTheSeparatorSheetTakesOneCharacter() {
    let sheet = SeparatorSheet(title: "Convert", button: "Convert", offersChoices: true, current: ",")
    #expect(sheet.chosen == ";")
    #expect(!sheet.field.isEnabled)
    sheet.popUp.selectItem(withTitle: "Other")
    sheet.popUp.sendAction(sheet.popUp.action, to: sheet.popUp.target)
    #expect(sheet.field.isEnabled)
    #expect(sheet.chosen == nil)
    sheet.field.stringValue = "#"
    #expect(sheet.chosen == "#")
}
