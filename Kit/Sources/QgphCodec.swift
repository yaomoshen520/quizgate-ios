import Foundation
import CryptoKit
import Security

/// `QGPH v1`：一张照片在服务器上的样子。布局与常量由黄金值表钉死，不许任何一端"顺手改一下"。
///
/// ```
/// "QGPH" | fileVersion(1) | fileId(16) | headerNonce(24) | sealedHeaderLen(4B 大端) | sealedHeader
///        | chunk_1(nonce24 | ct) | chunk_2(nonce24 | ct) | ...
/// ```
///
/// 三格写错了自己还测不出来的地方，都在这里钉死：块序号**从 1 起**、序号进 HKDF/AAD 时是
/// **4 字节大端**、头部与每块用**两把不同的派生密钥**（域分离）。
public enum QgphCodec {

    public static let magic = Data("QGPH".utf8)
    public static let fileVersion = 1
    public static let chunkBytes = QgCrypto.chunkBytes

    public struct Meta: Equatable {
        public var mime: String
        public var width: Int
        public var height: Int
        public var capturedAtMs: Int64
        public var chunkSize: Int
        public var chunkCount: Int
        public var dataSize: Int64
        public var plainSha256: String
        public var thumbFileId: Data
        public var thumbKeySeed: Data

        public init(mime: String, width: Int, height: Int, capturedAtMs: Int64, chunkSize: Int,
                    chunkCount: Int, dataSize: Int64, plainSha256: String, thumbFileId: Data,
                    thumbKeySeed: Data) {
            self.mime = mime
            self.width = width
            self.height = height
            self.capturedAtMs = capturedAtMs
            self.chunkSize = chunkSize
            self.chunkCount = chunkCount
            self.dataSize = dataSize
            self.plainSha256 = plainSha256
            self.thumbFileId = thumbFileId
            self.thumbKeySeed = thumbKeySeed
        }
    }

    public struct Opened: Equatable {
        public var fileId: Data
        public var meta: Meta
        public var plaintext: Data
    }

    // MARK: 密钥与 AAD

    public static func headerKey(_ fileKey: SymmetricKey) -> SymmetricKey {
        QgCrypto.hkdf(ikm: fileKey, info: Data("qgph-header-v1".utf8))
    }

    public static func chunkKey(_ fileKey: SymmetricKey, index: Int) -> SymmetricKey {
        QgCrypto.hkdf(ikm: fileKey, info: Data("qgph-chunk-v1".utf8) + QgCrypto.be32(index))
    }

    /// 头部 AAD 只绑 fileId：thumbFileId 本身在被密封的头部里，解密前拿不到它（v0.3.2 改的这条）。
    public static func headerAad(fileId: Data) -> Data {
        Data("qgph-v1|\(QgCrypto.hex(fileId))".utf8)
    }

    public static func chunkAad(fileId: Data, index: Int) -> Data {
        Data("qgph-v1|\(QgCrypto.hex(fileId))|chunk|\(QgCrypto.hex(QgCrypto.be32(index)))".utf8)
    }

    public static func headerPlaintext(_ meta: Meta) -> Data {
        let mime = Data(meta.mime.utf8)
        var header = Data([UInt8(fileVersion)])
        header.append(QgCrypto.be16(mime.count))
        header.append(mime)
        header.append(QgCrypto.be16(meta.width))
        header.append(QgCrypto.be16(meta.height))
        header.append(QgCrypto.be64(meta.capturedAtMs))
        header.append(QgCrypto.be32(meta.chunkSize))
        header.append(QgCrypto.be32(meta.chunkCount))
        header.append(QgCrypto.be64(meta.dataSize))
        header.append(QgCrypto.unhex(meta.plainSha256) ?? Data())
        header.append(meta.thumbFileId)
        header.append(meta.thumbKeySeed)
        return header
    }

    // MARK: 建包

    /// 块数只由 dataSize 与 chunkSize 决定：写侧算错的话读侧一定拒，但那时照片已经在服务器上了，
    /// 现场只会看到"上传成功、家长端永远打不开"。所以在这里就拦住。
    public static func chunkCount(dataSize: Int, chunkSize: Int) -> Int {
        (dataSize + chunkSize - 1) / chunkSize
    }

    /// 生产路径：每块一把新的随机 nonce。`chunkNonce` 只给测试注入确定性导出式用，
    /// 目的是让"复现黄金值表"这件事不去污染真实上传的随机性。
    public static func build(fileKey: SymmetricKey, fileId: Data, headerNonce: Data, meta: Meta,
                             plaintext: Data,
                             chunkNonce: (Int) -> Data = { _ in QgphCodec.randomNonce() }) -> Data? {
        guard fileId.count == 16, headerNonce.count == QgCrypto.nonceBytes,
              meta.chunkSize > 0, meta.dataSize == Int64(plaintext.count),
              meta.thumbFileId.count == 16, meta.thumbKeySeed.count == 16,
              meta.chunkCount == chunkCount(dataSize: plaintext.count, chunkSize: meta.chunkSize)
        else { return nil }
        guard let sealedHeader = QgCrypto.xchachaEncrypt(key: headerKey(fileKey), nonce: headerNonce,
                                                        plaintext: headerPlaintext(meta),
                                                        aad: headerAad(fileId: fileId)) else { return nil }
        var out = magic
        out.append(UInt8(fileVersion))
        out.append(fileId)
        out.append(headerNonce)
        out.append(QgCrypto.be32(sealedHeader.count))
        out.append(sealedHeader)

        var index = 1
        var offset = 0
        while offset < plaintext.count {
            let size = min(meta.chunkSize, plaintext.count - offset)
            let nonce = chunkNonce(index)
            guard nonce.count == QgCrypto.nonceBytes,
                  let ct = QgCrypto.xchachaEncrypt(key: chunkKey(fileKey, index: index), nonce: nonce,
                                                   plaintext: plaintext.subdata(in: offset ..< (offset + size)),
                                                   aad: chunkAad(fileId: fileId, index: index)) else { return nil }
            out.append(nonce)
            out.append(ct)
            offset += size
            index += 1
        }
        return out
    }

    // MARK: 解包（家长端看图）

    /// 解出来之前先做完三件复核（§8 不变量 11）：块数够不够、尾部有没有多余字节、
    /// 明文摘要是否等于头部里那一格。少任何一件，被截断或被拼接过的密文都会
    /// "成功解出一张错图"——那比直接报错糟得多，因为家长会在相册里摆一张孩子没拍过的东西。
    public static func open(fileKey: SymmetricKey, blob: Blob) -> Result<Opened, QgphError> {
        // 下面每个偏移都按"从 0 起"算。调用方递进来的若是一段切片，startIndex 不是 0，
        // 整包会错位解出另一张图来——那比直接报错糟得多。拷一次归零，比逐处补 startIndex 更难写错。
        let bytes = blob.bytes.startIndex == 0 ? blob.bytes : Data(blob.bytes)
        guard bytes.count > 50, bytes.starts(with: magic) else { return .failure(.notQgph) }
        guard Int(bytes[4]) == fileVersion else { return .failure(.fileVersion(Int(bytes[4])) ) }
        var at = 5
        guard bytes.count >= at + 16 + 24 + 4 else { return .failure(.truncated) }
        let fileId = bytes.subdata(in: at ..< (at + 16)); at += 16
        let headerNonce = bytes.subdata(in: at ..< (at + 24)); at += 24
        let sealedLen = readInt32(bytes, at); at += 4
        guard sealedLen > 0, bytes.count >= at + sealedLen else { return .failure(.truncated) }
        let sealedHeader = bytes.subdata(in: at ..< (at + sealedLen)); at += sealedLen

        guard let header = QgCrypto.xchachaDecrypt(key: headerKey(fileKey), nonce: headerNonce,
                                                   ciphertextAndTag: sealedHeader,
                                                   aad: headerAad(fileId: fileId)) else {
            // 头部解不开就到此为止。绝不回落到"blob 自己那份明文头"——那条路等于给伪造者留门。
            return .failure(.headerUnsealable)
        }
        guard let meta = parseHeader(header) else { return .failure(.headerMalformed) }
        // 头部里的块数必须由数据长度推出。这一格是写侧的自检，读侧靠它决定"尾块该读多长"。
        guard meta.chunkSize > 0, meta.dataSize > 0,
              meta.dataSize <= Int64(bytes.count), meta.chunkCount == Self.chunkCount(dataSize: Int(meta.dataSize), chunkSize: meta.chunkSize) else {
            return .failure(.headerMalformed)
        }

        var plain = Data()
        var index = 1
        while index <= meta.chunkCount {
            // 尾块按 dataSize 取短：孩子拍的一张图压完几百 KB，多半就是一块不满 1 MiB 的尾块。
            // 按满块长度读会一路读到 blob 外面（12-22 安卓侧就是这么把整张图判成"被动过"的）。
            let declared = min(meta.chunkSize, Int(meta.dataSize) - (index - 1) * meta.chunkSize)
            guard declared > 0 else { return .failure(.chunkMissing(declared: meta.chunkCount, got: index - 1)) }
            let ctSize = declared + QgCrypto.tagBytes
            guard bytes.count >= at + QgCrypto.nonceBytes + ctSize else {
                return .failure(.chunkMissing(declared: meta.chunkCount, got: index - 1))
            }
            let nonce = bytes.subdata(in: at ..< (at + QgCrypto.nonceBytes)); at += QgCrypto.nonceBytes
            let ct = bytes.subdata(in: at ..< (at + ctSize)); at += ctSize
            guard let piece = QgCrypto.xchachaDecrypt(key: chunkKey(fileKey, index: index), nonce: nonce,
                                                      ciphertextAndTag: ct,
                                                      aad: chunkAad(fileId: fileId, index: index)) else {
                return .failure(.chunkUnsealable(index: index))
            }
            plain.append(piece)
            index += 1
        }
        guard at == bytes.count else { return .failure(.trailingBytes(bytes.count - at)) }
        guard Int64(plain.count) == meta.dataSize else {
            return .failure(.sizeMismatch(plain: plain.count, declared: meta.dataSize))
        }
        guard QgCrypto.hex(QgCrypto.sha256([plain])) == meta.plainSha256 else {
            return .failure(.digestMismatch)
        }
        return .success(Opened(fileId: fileId, meta: meta, plaintext: plain))
    }

    /// 上传用的密文包（服务端只认这一坨字节，它的 sha256 就是要签名、也要交给服务端存的那一版摘要）。
    public struct Blob: Equatable {
        public var bytes: Data
        public init(_ bytes: Data) { self.bytes = bytes }
        public var sha256Hex: String { QgCrypto.hex(QgCrypto.sha256([bytes])) }
    }

    // MARK: fk_ct（§5.1：FK 随照片走的那一跳）

    /// AAD 绑住"哪条契约的哪个文件"。少绑任何一格，一条契约的包裹就能被搬到另一条上，
    /// 家长看到的会是"别家的照片挂在这条任务下面"，而签名对此一无所知。
    public static func fkAad(contractId: String, fileId: Data) -> Data {
        Data("qg-fk|\(contractId)|\(QgCrypto.hex(fileId))".utf8)
    }

    /// 返回的是信封里的 `ct`（密文 ‖ tag）；nonce 单独一格由调用方随 CipherEnvelope 上传。
    public static func wrapFileKey(collectionKey: SymmetricKey, contractId: String, fileId: Data,
                                   fileKey: SymmetricKey, nonce: Data = QgphCodec.randomNonce()) -> Data? {
        QgCrypto.xchachaEncrypt(key: collectionKey, nonce: nonce,
                                plaintext: fileKey.withUnsafeBytes { Data($0) },
                                aad: fkAad(contractId: contractId, fileId: fileId))
    }

    /// 家长端解一张图之前的第一跳。解不开就返回 nil，界面那句"这一张解不开"比硬猜一把fk 诚实。
    public static func unwrapFileKey(collectionKey: SymmetricKey, contractId: String, fileId: Data,
                                     nonce: Data, ct: Data) -> SymmetricKey? {
        guard let raw = QgCrypto.xchachaDecrypt(key: collectionKey, nonce: nonce, ciphertextAndTag: ct,
                                                aad: fkAad(contractId: contractId, fileId: fileId)),
              raw.count == 32 else { return nil }
        return SymmetricKey(data: raw)
    }

    // MARK: 提交摘要（§5.3）

    /// 把"哪一版密文、第几次、什么时候拍的、哪台设备"绑成一条串再签。
    /// 服务端搬不走它：改任何一个字段，家长端验签当场失败。
    public static func checkinMessage(contractId: String, seq: Int, cipherSha256Hex: String,
                                      thumbCipherSha256Hex: String, capturedAtMs: Int64,
                                      deviceId: String) -> Data {
        var out = Data("qg-checkin-v1".utf8); out.append(0)
        out.append(Data(contractId.utf8)); out.append(0)
        out.append(QgCrypto.be32(seq)); out.append(0)
        out.append(Data(cipherSha256Hex.utf8)); out.append(0)
        out.append(Data(thumbCipherSha256Hex.utf8)); out.append(0)
        out.append(QgCrypto.be64(capturedAtMs)); out.append(0)
        out.append(Data(deviceId.utf8))
        return out
    }

    // MARK: 内部

    private static func parseHeader(_ header: Data) -> Meta? {
        guard header.count >= 105, Int(header[0]) == fileVersion else { return nil }
        var at = 1
        let mimeLen = readInt16(header, at); at += 2
        guard mimeLen > 0, header.count >= at + mimeLen + 2 + 2 + 8 + 4 + 4 + 8 + 32 + 16 + 16 else { return nil }
        let mime = String(data: header.subdata(in: at ..< (at + mimeLen)), encoding: .utf8) ?? ""
        at += mimeLen
        let width = Int(readInt16(header, at)); at += 2
        let height = Int(readInt16(header, at)); at += 2
        let captured = readInt64(header, at); at += 8
        let chunkSize = readInt32(header, at); at += 4
        let chunkCount = readInt32(header, at); at += 4
        let dataSize = readInt64(header, at); at += 8
        let plainSha = QgCrypto.hex(header.subdata(in: at ..< (at + 32))); at += 32
        let thumbFileId = header.subdata(in: at ..< (at + 16)); at += 16
        let thumbKeySeed = header.subdata(in: at ..< (at + 16))
        guard chunkSize > 0, chunkCount > 0 else { return nil }
        return Meta(mime: mime, width: width, height: height, capturedAtMs: captured,
                    chunkSize: chunkSize, chunkCount: chunkCount, dataSize: dataSize,
                    plainSha256: plainSha, thumbFileId: thumbFileId, thumbKeySeed: thumbKeySeed)
    }

    private static func readInt16(_ data: Data, _ at: Int) -> Int {
        Int(data[data.startIndex + at]) << 8 | Int(data[data.startIndex + at + 1])
    }

    private static func readInt32(_ data: Data, _ at: Int) -> Int {
        let base = data.startIndex + at
        return Int(data[base]) << 24 | Int(data[base + 1]) << 16 | Int(data[base + 2]) << 8 | Int(data[base + 3])
    }

    private static func readInt64(_ data: Data, _ at: Int) -> Int64 {
        let base = data.startIndex + at
        var value: Int64 = 0
        for i in 0 ..< 8 { value = (value << 8) | Int64(data[base + i]) }
        return value
    }

    /// 24 字节随机 nonce。内部可见即可：默认的 chunkNonce 参数要引用它，
    /// 而生产路径的随机性不该被调用方随手替换成常量。
    public static func randomNonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: QgCrypto.nonceBytes)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // 系统随机源不可用时退回 URLSession 之外的兜底：宁可这批字节来自 CSPRNG 的替代实现，
            // 也不能让 nonce 变成全零（那等于同一把块密钥复用 nonce，XChaCha 的安全性当场归零）。
            for i in 0 ..< bytes.count { bytes[i] = UInt8.random(in: 0 ... 255) }
        }
        return Data(bytes)
    }
}

public enum QgphError: Error, Equatable {
    case notQgph
    case fileVersion(Int)
    case truncated
    case headerUnsealable
    case headerMalformed
    case chunkMissing(declared: Int, got: Int)
    case chunkUnsealable(index: Int)
    case trailingBytes(Int)
    case sizeMismatch(plain: Int, declared: Int64)
    case digestMismatch
}
