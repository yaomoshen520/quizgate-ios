import Foundation
import CryptoKit

/// 设备签名钥匙（§5.3）：孩子机每拍一张就要签一条摘要，家长端拿这 32 字节公钥验。
///
/// 这一层是"服务端换图家长能不能发现"的全部依据：服务端手里只有密文和这条签名，
/// 它没有 FK、也没有私钥，所以它既解不开图，也改不了"哪一版图算数"。
///
public enum QgSign {

    /// ed25519 私钥的 PKCS#8 包装前缀（16 字节），后面接 32 字节种子 = 完整 48 字节。
    static let pkcs8PrivatePrefix = Data([
        0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20,
    ])

    public struct KeyPair {
        let key: Curve25519.Signing.PrivateKey

        /// 新生成（第一次 enroll 时）。私钥只落 Keychain，不进 App Group——
        /// 三个扩展都不该能替孩子签名。
        public init() { key = Curve25519.Signing.PrivateKey() }

        /// 从 Keychain 里取出的 PKCS#8 恢复。字节不对就返回 nil，让调用方走"重新配对"而不是硬崩。
        public init?(pkcs8: Data) {
            guard pkcs8.count == 48, pkcs8.starts(with: QgSign.pkcs8PrivatePrefix),
                  let parsed = try? Curve25519.Signing.PrivateKey(rawRepresentation: pkcs8.suffix(32)) else { return nil }
            key = parsed
        }

        public var pkcs8: Data { QgSign.pkcs8PrivatePrefix + key.rawRepresentation }

        /// 交给服务端的就这 32 字节。
        public var publicRaw: Data { key.publicKey.rawRepresentation }

        public func signature(for message: Data) -> Data? { try? key.signature(for: message) }
    }

    public static let publicBytes = 32
    public static let signatureBytes = 64

    /// 家长端：只有对端的 32 字节公钥，也要能验。
    public static func verify(publicRaw: Data, message: Data, signature: Data) -> Bool {
        guard publicRaw.count == publicBytes, signature.count == signatureBytes else { return false }
        guard let peer = try? Curve25519.Signing.PublicKey(rawRepresentation: publicRaw) else { return false }
        return peer.isValidSignature(signature, signedData: message)
    }

    /// 固定种子 → 钥匙。生产路径不用它（生产用 `KeyPair()`），只有对表测试需要：
    /// 表里 `sign.private_seed` 那一格就是靠它把 iOS 也钉到同一个签名上。
    static func keyPair(seed: Data) -> KeyPair? {
        guard seed.count == 32 else { return nil }
        return KeyPair(pkcs8: pkcs8PrivatePrefix + seed)
    }
}
