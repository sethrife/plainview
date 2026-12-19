import Foundation
import Testing
import PlainviewKit

private let utf16LE = Data([0xFF, 0xFE]) + "a\r\né".data(using: .utf16LittleEndian)!

@Test(arguments: [
    Data(), Data("a\nb".utf8), Data("a\r\nb\r\n".utf8), Data("a\rb".utf8), Data("a\r\nb\nc\r".utf8),
    Data([0xEF, 0xBB, 0xBF]) + Data("é😀".utf8), utf16LE, Data([0x63, 0x61, 0x66, 0xE9]),
    Data("e\u{301} \u{FEFF} \u{2028}".utf8),
])
func everyFormatRoundTripsExactly(data: Data) throws {
    let (text, format) = try TextFile.decode(data)
    #expect(try TextFile.encode(text, as: format) == data)
}

@Test func detectsFormat() throws {
    #expect(try TextFile.decode(Data("a\r\nb".utf8)).text == "a\nb")
    #expect(try TextFile.decode(Data("a\r\nb".utf8)).format.lineEnding == .crlf)
    #expect(try TextFile.decode(Data("a\r\nb\n".utf8)).format.lineEnding == .mixed)
    #expect(try TextFile.decode(utf16LE).format.encodingName == "UTF-16 LE")
    #expect(try TextFile.decode(Data([0x63, 0xE9])).text == "cé")
}

@Test(arguments: [Data([0x00, 0x01, 0x02]), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), Data([0x81, 0xFF])])
func refusesBinary(data: Data) {
    #expect(throws: TextFile.Failure.notText) { try TextFile.decode(data) }
}

@Test func refusesCharactersTheEncodingCannotStore() throws {
    let format = try TextFile.decode(Data([0x63, 0xE9])).format
    #expect(throws: TextFile.Failure.cannotEncode("Windows Latin 1")) { try TextFile.encode("😀", as: format) }
}
