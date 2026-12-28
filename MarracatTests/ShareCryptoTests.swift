import CryptoKit
import XCTest
@testable import Marracat

/// The same fixed vector as the website's tests/fixtures/share-vector.json.
/// If either side changes, a share sealed on one stops opening on the other,
/// and one of the two tests fails.
final class ShareCryptoTests: XCTestCase {
    private let recipientPrivate = "1111111111111111111111111111111111111111111111111111111111111111"
    private let ephemeralPrivate = "2222222222222222222222222222222222222222222222222222222222222222"
    private let recipientPublic = "BAIX5hfwtkQ5KCePlpmeaaI6TywVK99tbN9m5bgCgtTtGUp968uXcS0t2jyoWqh2Wlb0X8dYWZZS8ol8ZTBuV5Q="
    private let expected = ShareCrypto.Envelope(
        ephemeral_key: "BNZak5d8qj0bCBhS/1ennkZfFmBXcwS66tUF3TpIWJzzUBheiVNy32Ih6joTdVfkc/3bZ1XwW9UHw8Uz/OnJEoU=",
        nonce: "AAECAwQFBgcICQoL",
        ciphertext: "OhOl5fTUuyOall5bARfLvOtYhMzOHUXObgN0GsRHauSEExKZEWDmY+TS/FGaTwxWzRxC6aGj4eqJo1XdqhEwg8fyemAdkiTBkUQ4m9wCQESD7RwXjlbd")
    private let message = ShareCrypto.Message(product_id: "koba-skincare-123", note: "Thought you would love this")

    private func key(_ hex: String) throws -> P256.KeyAgreement.PrivateKey {
        var bytes = Data(); var i = hex.startIndex
        while i < hex.endIndex { let j = hex.index(i, offsetBy: 2); bytes.append(UInt8(hex[i..<j], radix: 16)!); i = j }
        return try P256.KeyAgreement.PrivateKey(rawRepresentation: bytes)
    }

    func testPlaintextMatchesJavaScript() throws {
        XCTAssertEqual(String(decoding: try ShareCrypto.plaintext(message), as: UTF8.self),
                       #"{"note":"Thought you would love this","product_id":"koba-skincare-123"}"#)
    }

    func testSealReproducesTheWebsiteVector() throws {
        XCTAssertEqual(try key(recipientPrivate).publicKey.x963Representation.base64EncodedString(), recipientPublic)
        let nonce = try AES.GCM.Nonce(data: Data([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]))
        let sealed = try ShareCrypto.seal(message, to: recipientPublic, ephemeral: key(ephemeralPrivate), nonce: nonce)
        XCTAssertEqual(sealed, expected)
    }

    func testOpensWhatTheWebsiteSealed() throws {
        XCTAssertEqual(try ShareCrypto.open(expected, with: key(recipientPrivate)), message)
    }

    func testTamperingIsCaught() throws {
        var bytes = Data(base64Encoded: expected.ciphertext)!; bytes[3] ^= 1
        let tampered = ShareCrypto.Envelope(ephemeral_key: expected.ephemeral_key, nonce: expected.nonce, ciphertext: bytes.base64EncodedString())
        XCTAssertThrowsError(try ShareCrypto.open(tampered, with: key(recipientPrivate)))
    }

    // --- version 2: P-256 plus ML-KEM-768 -------------------------------------
    // The same values as the website's tests/fixtures/share-vector-v2.json.

    private let kemSeed = Data(repeating: 0x33, count: 64)
    private let kemPublic = "AQjM6uNz+0thb/UrvGI63/V63CzJALJHk8IQPmAjV5p5fCeMnfAOkWtEAKW2e1Bgk6KsVaAX/6lZ29anPkgnR+VQr7OX4dWQJTQEiVkG8FRJpWmAGcldsjMF4yeec1d5CEdYeXCG06ZcEzLLQuszHyi+55sAw2ZHhUWoIOdK0DdP54VI0DJ/FBrGQPcvaPudEUJpRcEa/SUuDYNFjuyYCGOp80PKcxuoo1x2DKxCb9AynTkrzBcN1uPNFXGQrUBkpOmydbhWfPOx0YrIymxCsCuJnAYcY8Gu7Rkx5pus4mq3dTLH6lkDSrxR+kCaXYSDPey8vAepDSyTsGzC81d82KtC0sfNBTgk6KdDrBSDh4RQlRW30LI+FCENCmUehNpjiakdnPSbGIw4oZkkuckpXDo5oiqbZhcIC3oZx4sbY7OjBMTF7wedYQAYrrdC3jiMPXF4mmExmkatPmGaY9HMeHUOygRy1HdZ2GUVfKp8JEEzq1WzquBRM5SxO8tqGbSO71q9GkLKkPmDs0MqNDOIlBBMDDqek0NcgOa9tguWo8y9t+vIuCCdGomBAoF29oEPMKetedNUe/lM7GtbSRbJ3VObyvIf7Zp8W4Wg0sKqWkWOXmJ0ZjWtwCivyke9fsnAljNQ9Ddu2/jLz8Avb9a4EwMhwHsQj4tgQiW+7hwl++C7Nbe4SlqpgDCbzKJwJZDK7YpSJRektDVLs3EXwTZm5uM9BckXeaMiOxlo7pxx6jfEHcysFrtqSmyidYbI2md/AMiJJDOABSJWV3tL0xbNAgu7yQJxzPld6owBSqibIcYi+tsT4GV0AEk1N2UKqSA39vljU6SvDDJYlMo5Kiu+sgZ0yFwM9TvFb9wOPsGICtLHtmMNyaiztiY8WBiojhewOiq+lYea0eZnybVlhIZDrJDHNTcfa7GE7EkAwAKuShYifBpQ6PKfILZ8t7aD91ZzIYl1WOtpwBxyPYQIQSxFK5abD5s6CRgAvDCrbGG0BNZXg9YPAEMJU+KhQWMWdJMl2KW7t/ylSTeD7NgauLBP+VEj3azKiQiCl4UmJZhwqjNeUMBu6lGRpQzBXVxFV4l+5BdkhHx0DXVKQymIqoAXSRMbRCOEfMwkt1MdopqF9xAo49Jdb+wLZluww8Nkj5h3FSZ5s6lDznCS2nFJ9uJA/vcGteEunkwB85GdtjMvc3c6BskuZUo1MMVUJ9zA4lWa1Zsc/FodlTFub8TDXSqDXZBYAPJ0O/UQ/jBMgemyU/dupdI04UIyWxa3b8pbFwePcZwvdSJ23+OT01kbI8G2qQwGy7Np+7OWGiuEE1wqTPRVmKhpvzE578OkyFOvmrqKvHxrEzOO1JsDJDacK+JgyLUDxEu3Hfadg8o4a8MIhOlkjJk4ZzR78CAgnTgqfndr2GRZw2srkiGWt0MbOGVM+EEGy/UJzxYf8LltOkGuY8Fe9ugeKRbEK6VTYCwdNttt1ZNrVtJ6ksVm/WsIEOwtrQwSyeR+h2TIRwOMUcMLesElEXtSVkFVtlEnlAiM1HKQ4Kif5aAnxkNF3rWlKamLdlhS6o0Nivp4cEQQvTrdlc0="
    private let expectedV2 = ShareCrypto.Envelope(
        ephemeral_key: "BNZak5d8qj0bCBhS/1ennkZfFmBXcwS66tUF3TpIWJzzUBheiVNy32Ih6joTdVfkc/3bZ1XwW9UHw8Uz/OnJEoU=",
        nonce: "AAECAwQFBgcICQoL",
        ciphertext: "7USWxX8G6hWqdpLhjJfzKfGKi93dsX5Vajm5GNCHpEKxImXpLF3ptfDvr6Dm5MS8n3kyzyIqBG5vijxi+qg7ZmUp/iUi/kx3dikPS6P51Cg3tlp0DOjg",
        kem_ct: "4qOuYkyYFnkSabPnW0wOrlgQoR0ls2/q42GEgvkt7PcxEXqOiJopEVD/p2SIcAtc9O6MzNC9YRJhOCOtoiICGhUyUcYTRhjLypIYrq2X1LNyqLk2mBjbSxtZtmFe1aFiBRQhuId6N7tUK8ds7adbafDfGN010obqOxmyBetc5FEiLewkE9AeFOfpLSbKjB8Pl5s7STkafCESlRlTwstQOK4AyJ9JyyTU631fhdLOj5/5dUlNDA8Ps82UN7yKBKmLfQ/usHbD3pijurg1TPShqpdetC2XSbGiYdh+MMUDOMBxQBo0dn54+kJmF+A/i83shgWLt/SYCPcxbM0Lv7IfBGrPLu3dclGcAjpgp7x6IEeUZ8DzT/vhouJm4ucvWegWuQyDpHtL55WqhqvMQUEnPpdfGjCpCtbvBTmPLu27yrHCHshl2s0GjkEJmrIospbWaGbuhYJIVZf2uv+L4BEhcbaYs8Z3sNhPTYMIwIXLBuk8eWXCvry4bPKTEJmKABa3NsPyvC8bgGlPn+97QtCJNK8Hu3kuyP7nIrmSrQbm0bMsazTKPY9x467eaWbIGAXLGh7RyJwT9ORBy2CPD4s7bv8RTF4iCTeMoHhqp3Rh6jURNREVXipSNrSmfN1aEIUYRGmHj6JTagkeZuPnm46/w87o6tyytJEp75t+GVTaQ65SIoJPmxkWVR9cPDQKWvcbmL90/xNlTdpxu5WS7FLlgJBOXh3YPlrnQjcFaQcl/GBlR9rs+18XonQ2nWSzsYPFKCuSd/N3o2DAL4u7M4lzC7k3nEwC0kNR3rhd7NT0hDmRqFJPdB04nBUqN/Pn40Mcy9J3SzrN8Ez3cOpDkRXVaFypzNqr0NWJXtHNf5xDQLOHqv7Y2YCbcHIa5OldoYTX7hbJw5DsxkBqjAskSmUlyijmAsoONQHom4iQ9loMK06odil81NvlwkpQJKACH0FLwpbtxgGzeqs4cWfgd8v9nC00+Oc+YaLJVoy4cLb0FCi/bL9lU6IWh5982OxKQVwWswv6FMmQQQLP4WmrzyId+8cKSUDw61z1B9+zfiqLH3W5QmTcqVZGZrgPuIDHA0055/HK7BiB5q1x1a9mxUVFoTa+NkTf5GFs6r/Y26XbpLwyq3o21aucSjpwzrByS9pUg9nE6d2QcM7c8bACIJyRyVaCdaJvvMIWzeTp3Qk+3652f/WDn+A8FkeMGbK4peVMErWE97z9txLptk4GEDGZt5WhLlqXQfBTFyCFVgF0xZTyEoOIcBa/KlVYKrTwosHqmUJvF+dBSxOUOnmpRaDh+v81MH1xSlZrOySin1xZowulBDWKB+VuJ31lXo2SrEQ9KHSV8Kj4D/uBOev2NxRq+aD5se9ZiAB9odIGy3HHnDjtuOoKW54AeDHOMrQMC+ByVNGEQzCY3eiSs8Gl33Ram6dnq19AqG3zT8Jdsw8x3tw=")

    func testTheSameSeedMakesTheSameMLKEMKeyAsTheWebsite() throws {
        try XCTSkipUnless(ShareCrypto.hasKEM, "ML-KEM needs iOS 26")
        XCTAssertEqual(ShareCrypto.kemPublicKey(seed: kemSeed), kemPublic)
    }

    func testOpensTheVersion2ShareTheWebsiteSealed() throws {
        try XCTSkipUnless(ShareCrypto.hasKEM, "ML-KEM needs iOS 26")
        XCTAssertEqual(try ShareCrypto.open(expectedV2, with: key(recipientPrivate), kemSeed: kemSeed), message)
    }

    func testVersion2NeedsBothKeys() throws {
        try XCTSkipUnless(ShareCrypto.hasKEM, "ML-KEM needs iOS 26")
        // No ML-KEM seed, or another device's: refused.
        XCTAssertThrowsError(try ShareCrypto.open(expectedV2, with: key(recipientPrivate)))
        XCTAssertThrowsError(try ShareCrypto.open(expectedV2, with: key(recipientPrivate), kemSeed: Data(repeating: 0x55, count: 64)))
        // The right ML-KEM seed with another device's P-256 key: refused.
        XCTAssertThrowsError(try ShareCrypto.open(expectedV2, with: P256.KeyAgreement.PrivateKey(), kemSeed: kemSeed))
        // One flipped bit in the ML-KEM ciphertext, or the ciphertext stripped to pass it off as version 1: refused.
        var ct = Data(base64Encoded: expectedV2.kem_ct!)!; ct[100] ^= 1
        var tampered = expectedV2; tampered.kem_ct = ct.base64EncodedString()
        XCTAssertThrowsError(try ShareCrypto.open(tampered, with: key(recipientPrivate), kemSeed: kemSeed))
        var stripped = expectedV2; stripped.kem_ct = nil
        XCTAssertThrowsError(try ShareCrypto.open(stripped, with: key(recipientPrivate), kemSeed: kemSeed))
    }

    func testVersion2RoundTripAndVersion1StillOpens() throws {
        try XCTSkipUnless(ShareCrypto.hasKEM, "ML-KEM needs iOS 26")
        let device = P256.KeyAgreement.PrivateKey()
        let devicePublic = device.publicKey.x963Representation.base64EncodedString()
        let kem = try XCTUnwrap(ShareCrypto.newKEMKey())
        XCTAssertEqual(kem.seed.count, ShareCrypto.KEMSize.seed)
        XCTAssertEqual(Data(base64Encoded: kem.publicKey)?.count, ShareCrypto.KEMSize.publicKey)
        let sealed = try ShareCrypto.seal(message, to: devicePublic, kemKey: kem.publicKey)
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(sealed.kem_ct))?.count, ShareCrypto.KEMSize.ciphertext)
        XCTAssertEqual(try ShareCrypto.open(sealed, with: device, kemSeed: kem.seed), message)
        // A friend's device with no ML-KEM key is sent version 1, and this phone still opens version 1.
        let plain = try ShareCrypto.seal(message, to: devicePublic)
        XCTAssertNil(plain.kem_ct)
        XCTAssertEqual(try ShareCrypto.open(plain, with: device, kemSeed: kem.seed), message)
        // A malformed ML-KEM key is refused before anything is sealed.
        let notAKey = Data("not a key".utf8).base64EncodedString()
        XCTAssertThrowsError(try ShareCrypto.seal(message, to: devicePublic, kemKey: notAKey))
    }

    func testAnEnvelopeWithoutAnMLKEMCiphertextDecodesAndEncodesAsBefore() throws {
        // What an older server row, an older app and an older website all send.
        let old = #"{"ephemeral_key":"a","nonce":"b","ciphertext":"c"}"#
        let decoded = try JSONDecoder().decode(ShareCrypto.Envelope.self, from: Data(old.utf8))
        XCTAssertNil(decoded.kem_ct)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self).contains("kem_ct"))
        // A Keychain entry saved before ML-KEM still loads.
        let stored = try JSONDecoder().decode(DeviceKey.Stored.self, from: Data(#"{"deviceID":"d1","privateKey":"AQID"}"#.utf8))
        XCTAssertNil(stored.kemSeed)
        XCTAssertNil(stored.kemPublished)
    }

    func testRoundTripWithFreshKeys() throws {
        let device = P256.KeyAgreement.PrivateKey()
        let sealed = try ShareCrypto.seal(message, to: device.publicKey.x963Representation.base64EncodedString())
        XCTAssertEqual(try ShareCrypto.open(sealed, with: device), message)
        XCTAssertThrowsError(try ShareCrypto.open(sealed, with: P256.KeyAgreement.PrivateKey()), "another device must not open it")
    }
}
