import Foundation
import CryptoKit

import Sodium
import Clibsodium

/// CryptoKit handles HKDF and SHA-256. libsodium owns the entire XChaCha20-Poly1305 operation.
public enum QgCrypto {

    public static let nonceBytes = 24
    public static let tagBytes = 16
    public static let chunkBytes = 1024 * 1024

    // MARK: 摘要与十六进制

    public static func sha256(_ parts: [Data]) -> Data {
        var digest = SHA256()
        for part in parts { digest.update(data: part) }
        return Data(digest.finalize())
    }

    public static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    static func hex(_ key: SymmetricKey) -> String { key.withUnsafeBytes { hex(Data($0)) } }

    public static func unhex(_ text: String) -> Data? {
        guard text.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    // MARK: HKDF

    /// HKDF-SHA256(ikm, info, salt)，取 32 字节。表里 `hkdf.*` 那几行就是它。
    ///
    /// 手写而不调 CryptoKit 的 `HKDF<SHA256>`：那个静态方法的标签随 SDK 版本变（16 的 SDK 上
    /// 直接报 "has no member"），而这一层拆开来就是两轮 HMAC，没有值得交给系统的部分。
    /// salt 写 32 个零和表里写的空串是同一把 HMAC 密钥——两者都零填充到 64 字节的 block，实测同值。
    public static func hkdf(ikm: SymmetricKey, info: Data, length: Int = 32) -> SymmetricKey {
        let ikmBytes = ikm.withUnsafeBytes { Data($0) }
        let prk = Data(HMAC<SHA256>.authenticationCode(
            for: ikmBytes, using: SymmetricKey(data: Data(repeating: 0, count: 32))))
        let prkKey = SymmetricKey(data: prk)
        var okm = Data()
        var previous = Data()
        var counter: UInt8 = 1
        while okm.count < length {
            previous = Data(HMAC<SHA256>.authenticationCode(
                for: previous + info + Data([counter]), using: prkKey))
            okm += previous
            counter += 1
        }
        return SymmetricKey(data: Data(okm.prefix(length)))
    }

    private static let sodium = Sodium()

    public static func xchachaEncrypt(key: SymmetricKey, nonce: Data, plaintext: Data, aad: Data) -> Data? {
        guard key.bitCount == 256, nonce.count == nonceBytes else { return nil }
        _ = sodium
        var output = [UInt8](repeating: 0, count: plaintext.count + tagBytes)
        var written: UInt64 = 0
        let status = key.withUnsafeBytes { raw in
            crypto_aead_xchacha20poly1305_ietf_encrypt(
                &output, &written, Array(plaintext), UInt64(plaintext.count),
                Array(aad), UInt64(aad.count), nil, Array(nonce), raw.bindMemory(to: UInt8.self).baseAddress!)
        }
        guard status == 0, written == UInt64(output.count) else { return nil }
        return Data(output)
    }

    public static func xchachaDecrypt(key: SymmetricKey, nonce: Data, ciphertextAndTag: Data, aad: Data) -> Data? {
        guard key.bitCount == 256, nonce.count == nonceBytes, ciphertextAndTag.count >= tagBytes,
              let bytes = sodium.aead.xchacha20poly1305ietf.decrypt(
                authenticatedCipherText: Array(ciphertextAndTag), secretKey: key.withUnsafeBytes { Array($0) },
                nonce: Array(nonce), additionalData: Array(aad)) else { return nil }
        return Data(bytes)
    }

    // MARK: 大端编码（协议与摘要里全是网络序）

    public static func be16(_ value: Int) -> Data {
        Data([UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    public static func be32(_ value: Int) -> Data {
        Data([UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
              UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    public static func be64(_ value: Int64) -> Data {
        var out = Data(count: 8)
        for i in 0 ..< 8 { out[i] = UInt8(truncatingIfNeeded: value >> (56 - 8 * i)) }
        return out
    }
}
