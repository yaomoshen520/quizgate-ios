import XCTest
import CryptoKit
@testable import QuizGateKit

// Independent PyNaCl test vectors. These are synthetic keys, never used by the app.
final class FamilyPairingTests: XCTestCase {
    func testSealedDeviceAndContract() throws {
        let keys = DeviceKeyStore.Keys(signPkcs8: Data(),
            dhPrivate: try XCTUnwrap(QgCrypto.unhex("d69456b6ee84ba92a1c34409fc9c0d0818145134a7da903e46c8b3eb45d27f68")),
            dhPublic: try XCTUnwrap(QgCrypto.unhex("3146c24a3b633aebba391a99e2632a581863fe99eb068dce511182c42b089c2c")), signPublic: Data())
        var envelope = Quizgate_CipherEnvelope()
        envelope.alg = "x25519-sealedbox"
        envelope.keyVersion = 1
        envelope.ct = try XCTUnwrap(QgCrypto.unhex("ddd538235a155ee46993ba5c3925ac2d0dd251cb3a25f42945c9e490924b273611448559fe592795e5101bb5588c14e48067eb79299e5d83be2f895aaea184f2bb83cb145936e3628d6174931dcab4dc"))
        let family = try FamilyPairing.open(envelope, keys: keys)
        XCTAssertEqual(QgCrypto.hex(family), "bac1c570d8b4cd3d785fcea3c339d0741413606f4832fbfea4e71e11f7ac3255")
        envelope.ct[0] ^= 1
        XCTAssertThrowsError(try FamilyPairing.open(envelope, keys: keys))
        var contract = Quizgate_Contract()
        contract.childID = "42"
        contract.collectionKeyCt.alg = "xchacha20poly1305-ietf"
        contract.collectionKeyCt.keyVersion = 1
        contract.collectionKeyCt.aad = Data("qg-ck-v1|42".utf8)
        contract.collectionKeyCt.nonce = Data(0..<24)
        contract.collectionKeyCt.ct = try XCTUnwrap(QgCrypto.unhex("10fef4a39a6208002ef8a23a43c040af0de38f719b3936c8c5c04a5ece3357a3a9b7d5ece285a2026d93ee959a223c48"))
        let key = try XCTUnwrap(FamilyPairing.collection(contract, family: family))
        XCTAssertEqual(QgCrypto.hex(key), "7c3d6042c2c1b67a8816c2b6305ab1efea32e7674ad9fc92939b4da1362aecb7")
        contract.childID = "43"
        XCTAssertNil(FamilyPairing.collection(contract, family: family))
    }

    func testDeviceIdentityRoundTrip() throws {
        let keys = DeviceKeyStore.generate()
        let stored = try JSONEncoder().encode(keys)
        let restored = try JSONDecoder().decode(DeviceKeyStore.Keys.self, from: stored)
        let signer = try XCTUnwrap(QgSign.KeyPair(pkcs8: restored.signPkcs8))
        XCTAssertEqual(signer.publicRaw, keys.signPublic)
        XCTAssertNil(QgSign.KeyPair(pkcs8: Data(repeating: 0, count: 48)))
    }
}
