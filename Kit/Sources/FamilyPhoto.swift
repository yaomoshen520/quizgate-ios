import Foundation
import Security
import CryptoKit

/// 一张照片从"相机交出的 JPEG"到"可以上传的那坨字节"的全过程。
///
/// 放在 Kit 而不是视图层，理由有三个：三个扩展将来也会拍（合影那一格）、
/// 它必须能对着黄金值表测、以及最要紧的——**明文只在这一层的局部变量里活着的几十毫秒**，
/// 散到 SwiftUI 的 @State 里就等于把孩子的照片留在进程内存里等人来捞。
public enum FamilyPhoto {

    public struct Sealed: Equatable {
        public var fileId: Data
        public var capturedAtMs: Int64
        public var blob: Data
        public var cipherSha256: String
        public var chunkCount: Int
        public var plainSha256: String
        public var width: Int
        public var height: Int
        /// 交给服务端的 fk_ct 三格（CipherEnvelope 的 ct/nonce/aad 由调用方组装）。
        public var wrapNonce: Data
        public var wrapCt: Data

        public var fileSize: Int64 { Int64(blob.count) }
    }

    /// `chunkSize` 固定 1 MiB（§5.2 钉的），但**照片基本不满一块**：尾块那一格此前四端都没测过，
    /// 见黄金值表 `tail.*` 与本轮说明——真实一张 400 KB 的图走的就是"一块、且是短的这一块"。
    public static func seal(plaintext: Data, width: Int, height: Int, capturedAtMs: Int64,
                           collectionKey: SymmetricKey, contractId: String,
                           thumbFileId: Data = Data(repeating: 0, count: 16),
                           thumbKeySeed: Data = Data(repeating: 0, count: 16)) -> Sealed? {
        guard !plaintext.isEmpty, width > 0, height > 0 else { return nil }
        let fileId = random(16)
        let fileKey = SymmetricKey(data: random(32))
        let plainSha = QgCrypto.hex(QgCrypto.sha256([plaintext]))
        let chunkCount = QgphCodec.chunkCount(dataSize: plaintext.count, chunkSize: QgphCodec.chunkBytes)
        let meta = QgphCodec.Meta(mime: "image/jpeg", width: width, height: height,
                                  capturedAtMs: capturedAtMs, chunkSize: QgphCodec.chunkBytes,
                                  chunkCount: chunkCount, dataSize: Int64(plaintext.count),
                                  plainSha256: plainSha, thumbFileId: thumbFileId,
                                  thumbKeySeed: thumbKeySeed)
        let wrapNonce = QgphCodec.randomNonce()
        guard let blob = QgphCodec.build(fileKey: fileKey, fileId: fileId,
                                         headerNonce: QgphCodec.randomNonce(), meta: meta,
                                         plaintext: plaintext),
              let ct = QgphCodec.wrapFileKey(collectionKey: collectionKey, contractId: contractId,
                                             fileId: fileId, fileKey: fileKey, nonce: wrapNonce)
        else { return nil }
        return Sealed(fileId: fileId, capturedAtMs: capturedAtMs, blob: blob,
                      cipherSha256: QgCrypto.hex(QgCrypto.sha256([blob])), chunkCount: chunkCount,
                      plainSha256: plainSha, width: width, height: height, wrapNonce: wrapNonce, wrapCt: ct)
    }

    /// §5.3：签的是"整包密文的摘要"，不是明文摘要。服务端能改的只有那一坨字节，
    /// 所以要把它能改的东西全部纳入签名覆盖范围。
    public static func signature(sealed: Sealed, signing: QgSign.KeyPair, contractId: String, seq: Int,
                                 thumbCipherSha256: String, capturedAtMs: Int64, deviceId: String) -> Data? {
        let message = QgphCodec.checkinMessage(contractId: contractId, seq: seq,
                                               cipherSha256Hex: sealed.cipherSha256,
                                               thumbCipherSha256Hex: thumbCipherSha256,
                                               capturedAtMs: capturedAtMs, deviceId: deviceId)
        return signing.signature(for: message)
    }

    private static func random(_ bytes: Int) -> Data {
        var out = [UInt8](repeating: 0, count: bytes)
        if SecRandomCopyBytes(kSecRandomDefault, out.count, &out) != errSecSuccess {
            for i in 0 ..< out.count { out[i] = UInt8.random(in: 0 ... 255) }
        }
        return Data(out)
    }
}
