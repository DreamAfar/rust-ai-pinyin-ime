import XCTest

final class SyncEnvelopeTests: XCTestCase {
    func testSealOpenRoundTrip() throws {
        let plain = Data(#"{"version":1,"payload":{"hello":"同步加密"}}"#.utf8)
        let sealed = try SyncEnvelope.seal(plain, file: "common.json", passphrase: "correct horse battery staple")
        let text = String(data: sealed, encoding: .utf8)
        XCTAssertTrue(text?.hasPrefix(SyncEnvelope.prefix) == true)
        XCTAssertFalse(text?.contains("同步加密") == true)
        let opened = try SyncEnvelope.open(sealed, file: "common.json", passphrase: "correct horse battery staple")
        XCTAssertEqual(opened, plain)
    }

    func testRejectsWrongPassphraseAndWrongFile() throws {
        let sealed = try SyncEnvelope.seal(Data("payload".utf8), file: "phrases.json", passphrase: "pass-1")
        XCTAssertThrowsError(try SyncEnvelope.open(sealed, file: "phrases.json", passphrase: "pass-2"))
        XCTAssertThrowsError(try SyncEnvelope.open(sealed, file: "clipboard.json", passphrase: "pass-1"))
    }

    func testDetectsLegacyPlaintext() {
        XCTAssertFalse(SyncEnvelope.isEnvelope(Data(#"{"version":1}"#.utf8)))
    }
}
