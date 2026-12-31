import XCTest
import CryptoKit
import Sodium
@testable import QuizGateKit

/// 拿跨端黄金值表逐格验 iOS 这一份实现。
///
/// 表本身在 `anti-addiction/tools/qgph-golden.txt`，期望值由
/// `tools/gen-qgph-golden-swift.py` 生成成 `QgphGoldenVectors.swift` 带进包（CI 上没有那个仓）。
/// 这张表是格式的**唯一裁判**：四端各写一份实现时，只要有一端的块序号从 0 起、把大小端写反、
/// 或者忘了头部与块的域分离，它自己加解密都是自洽的、测不出来——只有和同一份期望值对表才会红。
final class FamilyCryptoTests: XCTestCase {

    private func row(_ key: String) -> String {
        guard let value = QgphGolden.rows[key] else {
            XCTFail("生成的期望值里没有 \(key)：重跑 tools/gen-qgph-golden-swift.py")
            return ""
        }
        return value
    }

    private func data(_ key: String) -> Data {
        guard let raw = QgCrypto.unhex(row(key)) else {
            XCTFail("\(key) 不是十六进制")
            return Data()
        }
        return raw
    }

    private var fk: SymmetricKey { SymmetricKey(data: data("const.FK")) }

    /// 表里的明文是「每 32 字节一块、由标签导出」的确定性数据；size 不是 32 倍数时截断。
    private func goldenPlain(_ size: Int) -> Data {
        var out = Data()
        var i = 0
        while out.count < size {
            out.append(QgCrypto.sha256([Data("qg-golden|plain|".utf8) + QgCrypto.be32(i)]))
            i += 1
        }
        return out.prefix(size)
    }

    private func chunkNonce(_ index: Int) -> Data {
        QgCrypto.sha256([Data("qg-golden|chunk-nonce|".utf8) + QgCrypto.be32(index)]).prefix(QgCrypto.nonceBytes)
    }

    private func meta(_ plain: Data, chunkCount: Int) -> QgphCodec.Meta {
        QgphCodec.Meta(mime: "image/jpeg", width: 1080, height: 2400, capturedAtMs: 1_797_588_606_180,
                       chunkSize: QgphCodec.chunkBytes, chunkCount: chunkCount,
                       dataSize: Int64(plain.count),
                       plainSha256: QgCrypto.hex(QgCrypto.sha256([plain])),
                       thumbFileId: data("const.thumbFileId"), thumbKeySeed: data("const.thumbKeySeed"))
    }

    private func build(_ plain: Data, chunkCount: Int) -> Data {
        guard let blob = QgphCodec.build(fileKey: fk, fileId: data("const.fileId"),
                                         headerNonce: data("const.headerNonce"),
                                         meta: meta(plain, chunkCount: chunkCount), plaintext: plain,
                                         chunkNonce: chunkNonce) else {
            XCTFail("建包失败"); return Data()
        }
        return blob
    }

    // MARK: 原语

    func testHkdf与hchacha逐位对表() {
        XCTAssertEqual(row("hkdf.HK_header"),
                       QgCrypto.hex(QgCrypto.hkdf(ikm: fk, info: Data("qgph-header-v1".utf8))))
        for i in [1, 2] {
            XCTAssertEqual(row("hkdf.chunkKey[\(i)]"),
                           QgCrypto.hex(QgphCodec.chunkKey(fk, index: i)), "块号 \(i) 的派生密钥不对")
        }
        // 反例（表里 ce.chunk_key_i_from_0 / ce.header_key_equals_chunk_key）：
        // 序号从 0 起、或头部与块共用一把密钥，都必须得到另一把钥匙。
        XCTAssertNotEqual(QgphCodec.chunkKey(fk, index: 0).withUnsafeBytes { Array($0) },
                          QgphCodec.chunkKey(fk, index: 1).withUnsafeBytes { Array($0) })
        XCTAssertNotEqual(QgphCodec.headerKey(fk).withUnsafeBytes { Array($0) },
                          QgphCodec.chunkKey(fk, index: 1).withUnsafeBytes { Array($0) })
    }

    func testWrongNonceAndTamper() throws {
        let key = SymmetricKey(size: .bits256)
        let nonce = QgphCodec.randomNonce()
        let value = Data("photo".utf8)
        let ct = try XCTUnwrap(QgCrypto.xchachaEncrypt(key: key, nonce: nonce, plaintext: value, aad: Data()))
        XCTAssertEqual(QgCrypto.xchachaDecrypt(key: key, nonce: nonce, ciphertextAndTag: ct, aad: Data()), value)
        XCTAssertNil(QgCrypto.xchachaDecrypt(key: key, nonce: nonce, ciphertextAndTag: ct, aad: value))
        XCTAssertNil(QgCrypto.xchachaDecrypt(key: key, nonce: Data(), ciphertextAndTag: ct, aad: Data()))
    }

    // MARK: 格式

    func test头部明文与密封头对表() {
        let plain = goldenPlain(2 * QgphCodec.chunkBytes)
        XCTAssertEqual(row("const.plainSha256"), QgCrypto.hex(QgCrypto.sha256([plain])))
        let header = QgphCodec.headerPlaintext(meta(plain, chunkCount: 2))
        XCTAssertEqual(row("header.plaintext_sha256"), QgCrypto.hex(QgCrypto.sha256([header])))
        let sealed = QgCrypto.xchachaEncrypt(key: QgphCodec.headerKey(fk), nonce: data("const.headerNonce"),
                                             plaintext: header,
                                             aad: QgphCodec.headerAad(fileId: data("const.fileId")))
        XCTAssertEqual(row("header.sealed"), QgCrypto.hex(sealed ?? Data()))
        XCTAssertEqual(Int(row("header.sealed_len")) ?? 0, sealed?.count ?? 0)
    }

    func test整包字节与摘要对表() {
        let plain = goldenPlain(2 * QgphCodec.chunkBytes)
        let blob = build(plain, chunkCount: 2)
        XCTAssertEqual(Int(row("blob.len")) ?? 0, blob.count)
        XCTAssertEqual(row("blob.sha256"), QgCrypto.hex(QgCrypto.sha256([blob])))
    }

    /// 尾块不满的那一格——真实照片的基本形状。表里 `blob.*` 那份正好 2 MiB、两块都满，
    /// 所以这条路径此前在四端一次都没走过（12-22 写 iOS 解包时才发现安卓按满块长度读尾块，
    /// 会一路读到 blob 外面，把整张图判成"被动过"）。
    func test尾块短的包对表并原样解回() {
        let size = Int(row("tail.data_size")) ?? 0
        let count = Int(row("tail.chunk_count")) ?? 0
        let plain = goldenPlain(size)
        let blob = build(plain, chunkCount: count)
        XCTAssertEqual(Int(row("tail.blob.len")) ?? 0, blob.count)
        XCTAssertEqual(row("tail.blob.sha256"), QgCrypto.hex(QgCrypto.sha256([blob])))
        XCTAssertEqual(Int(row("tail.chunk[2].ct_len")) ?? 0,
                       (Int(row("tail.last_chunk.bytes_in_blob")) ?? 0) - QgCrypto.nonceBytes)

        switch QgphCodec.open(fileKey: fk, blob: .init(blob)) {
        case .success(let opened):
            XCTAssertEqual(plain, opened.plaintext)
            XCTAssertEqual(Int64(size), opened.meta.dataSize)
            XCTAssertEqual(count, opened.meta.chunkCount)
        case .failure(let error):
            XCTFail("尾块不满的包应当能解开，实际失败：\(error)")
        }

        // 反例（ce.tail_drop_last_chunk）：整块砍掉尾块，块数复核必须拦下
        let tailBytes = (Int(row("tail.last_chunk.bytes_in_blob")) ?? 0)
        assertRejected(blob.prefix(blob.count - tailBytes), "整块丢掉尾块")
        // 反例：尾巴多一个字节，"必须正好读完"那一格不能是摆设
        assertRejected(blob + Data([7]), "尾部多一字节")
    }

    func test解包对三种篡改当场报错() {
        let plain = goldenPlain(2 * QgphCodec.chunkBytes)
        let blob = build(plain, chunkCount: 2)
        switch QgphCodec.open(fileKey: fk, blob: .init(blob)) {
        case .success(let opened): XCTAssertEqual(plain, opened.plaintext)
        case .failure(let error): XCTFail("完好的一份应当解得开：\(error)")
        }
        // 砍掉最后一块：头部仍声明 2 块
        assertRejected(blob.prefix(blob.count - (QgphCodec.chunkBytes + QgCrypto.tagBytes
                       + QgCrypto.nonceBytes)), "整块砍掉")
        // 翻转最后一个字节（tag 的一个 bit）
        var flipped = blob
        flipped[flipped.count - 1] = flipped[flipped.count - 1] ^ 0x01
        assertRejected(flipped, "tag 翻一个 bit")
        // 换一把 FK：不能"解出一点像样的东西"
        let other = SymmetricKey(data: QgCrypto.sha256([Data("别的家庭".utf8)]))
        switch QgphCodec.open(fileKey: other, blob: .init(blob)) {
        case .success: XCTFail("别的密钥不该解得开")
        case .failure(.headerUnsealable): break
        case .failure(let error): XCTFail("应当在头部就被 tag 拦下，实际：\(error)")
        }
    }

    func testaad与跨块拼接反例() {
        let fileId = data("const.fileId")
        // AAD 里动一个字符必须解不开（表里 ce.aad_tamper）
        let header = QgphCodec.headerPlaintext(meta(goldenPlain(2 * QgphCodec.chunkBytes), chunkCount: 2))
        let sealed = QgCrypto.xchachaEncrypt(key: QgphCodec.headerKey(fk), nonce: data("const.headerNonce"),
                                            plaintext: header, aad: QgphCodec.headerAad(fileId: fileId))!
        XCTAssertNotNil(QgCrypto.xchachaDecrypt(key: QgphCodec.headerKey(fk), nonce: data("const.headerNonce"),
                                                ciphertextAndTag: sealed,
                                                aad: QgphCodec.headerAad(fileId: fileId)))
        XCTAssertNil(QgCrypto.xchachaDecrypt(key: QgphCodec.headerKey(fk), nonce: data("const.headerNonce"),
                                             ciphertextAndTag: sealed,
                                             aad: QgphCodec.headerAad(fileId: fileId) + Data("x".utf8)),
                     "改 AAD 必须解不开")
        // 第 1 块的密文拿第 2 块的 AAD 去解，必须当场失败（ce.chunk_cross_index_splice）
        let seg = goldenPlain(QgphCodec.chunkBytes)
        let ct = QgCrypto.xchachaEncrypt(key: QgphCodec.chunkKey(fk, index: 1), nonce: chunkNonce(1),
                                         plaintext: seg, aad: QgphCodec.chunkAad(fileId: fileId, index: 1))!
        XCTAssertNil(QgCrypto.xchachaDecrypt(key: QgphCodec.chunkKey(fk, index: 2), nonce: chunkNonce(1),
                                             ciphertextAndTag: ct,
                                             aad: QgphCodec.chunkAad(fileId: fileId, index: 2)))
        // 序号写反字节序也必须得到另一把钥匙（ce.chunk_key_little_endian）
        var little = QgCrypto.be32(1)
        little.reverse()
        XCTAssertNotEqual(QgphCodec.chunkKey(fk, index: 1).withUnsafeBytes { Array($0) },
                          QgCrypto.hkdf(ikm: fk, info: Data("qgph-chunk-v1".utf8) + little)
                              .withUnsafeBytes { Array($0) })
    }

    /// fk_ct：照片密钥的包裹。这一格 12-22 才补上——原本 proto 与表结构里没有任何地方装得下它，
    /// 家长拿到密文永远解不开。封法必须先钉进黄金值表（`fk_wrap.*`）再四端同批落。
    func test照片密钥包裹对表且换契约就解不开() {
        let contractId = row("sign.contract_id")
        let fileId = data("const.fileId")
        let ck = SymmetricKey(data: data("const.CK"))
        let nonce = data("const.fkWrapNonce")
        let ct = QgphCodec.wrapFileKey(collectionKey: ck, contractId: contractId, fileId: fileId,
                                       fileKey: fk, nonce: nonce)
        XCTAssertEqual(row("fk_wrap.aad"),
                       String(decoding: QgphCodec.fkAad(contractId: contractId, fileId: fileId), as: UTF8.self))
        XCTAssertEqual(row("fk_wrap.ct"), QgCrypto.hex(ct ?? Data()))
        XCTAssertEqual(Int(row("fk_wrap.ct_len")) ?? 0, ct?.count ?? 0)
        let back = QgphCodec.unwrapFileKey(collectionKey: ck, contractId: contractId, fileId: fileId,
                                           nonce: nonce, ct: ct ?? Data())
        XCTAssertEqual(fk.withUnsafeBytes { Array($0) }, back?.withUnsafeBytes { Array($0) })
        // 反例（ce.fk_wrap_aad_contract）：AAD 里的契约号换掉必须解不开
        XCTAssertNil(QgphCodec.unwrapFileKey(collectionKey: ck, contractId: "ct_0000000000000002",
                                             fileId: fileId, nonce: nonce, ct: ct ?? Data()))
        // 反例（ce.fk_wrap_key_is_ck_not_fmk）：封它的是 CK，不是 FMK
        XCTAssertNil(QgphCodec.unwrapFileKey(collectionKey: SymmetricKey(data: data("const.FMK")),
                                             contractId: contractId, fileId: fileId, nonce: nonce,
                                             ct: ct ?? Data()))
    }

    func test提交摘要与签名对表() throws {
        let blob = build(goldenPlain(2 * QgphCodec.chunkBytes), chunkCount: 2)
        let message = QgphCodec.checkinMessage(
            contractId: row("sign.contract_id"), seq: Int(row("sign.seq")) ?? 0,
            cipherSha256Hex: QgCrypto.hex(QgCrypto.sha256([blob])),
            thumbCipherSha256Hex: row("sign.thumb_cipher_sha256"),
            capturedAtMs: Int64(row("sign.captured_at")) ?? 0, deviceId: row("sign.device_id"))
        XCTAssertEqual(row("sign.sigMsg_sha256"), QgCrypto.hex(QgCrypto.sha256([message])))

        // 固定种子、公钥和消息摘要必须与其他端完全一致。
        guard let pair = QgSign.keyPair(seed: data("sign.private_seed")) else {
            return XCTFail("固定种子导不进 ed25519 私钥——iOS 与安卓拿到的就不是同一把钥匙")
        }
        XCTAssertEqual(32, pair.publicRaw.count)
        XCTAssertEqual(row("sign.pubkey"), QgCrypto.hex(pair.publicRaw))
        // CryptoKit 不承诺每次输出相同字节。双向验证：iOS 验固定签名，
        // 家长端同款 libsodium 用向量公钥验 iOS 实际输出。
        let reference = data("sign.ed25519_sig")
        XCTAssertTrue(QgSign.verify(publicRaw: pair.publicRaw, message: message, signature: reference))
        let sig = try XCTUnwrap(pair.signature(for: message))
        XCTAssertEqual(sig.count, QgSign.signatureBytes)
        XCTAssertTrue(QgSign.verify(publicRaw: pair.publicRaw, message: message, signature: sig))
        let verifier = Sodium().sign
        let publicKey = Array(data("sign.pubkey"))
        XCTAssertTrue(verifier.verify(message: Array(message), publicKey: publicKey, signature: Array(sig)))
        // 反例：换一版密文（摘要动一个 bit），验签必须废——这是"服务端换图家长能发现"的全部依据
        let swapped = QgphCodec.checkinMessage(
            contractId: row("sign.contract_id"), seq: Int(row("sign.seq")) ?? 0,
            cipherSha256Hex: QgCrypto.hex(QgCrypto.sha256([Data("换过的一张".utf8)])),
            thumbCipherSha256Hex: row("sign.thumb_cipher_sha256"),
            capturedAtMs: Int64(row("sign.captured_at")) ?? 0, deviceId: row("sign.device_id"))
        XCTAssertFalse(QgSign.verify(publicRaw: pair.publicRaw, message: swapped, signature: sig))
        XCTAssertFalse(verifier.verify(message: Array(swapped), publicKey: publicKey, signature: Array(sig)))
    }

    /// 新加的期望值必须真能报红：把一处格式写错，本文件应当立刻有测试失败。
    /// （"全绿"本身不是证据，除非同一套断言证明过自己能抓到反例。）
    func test生成物没和表脱节() {
        let expected = QgphGolden.rows.count
        XCTAssertGreaterThan(expected, 40, "生成的期望值太少，多半是脚本没跑完")
        XCTAssertEqual("true", QgphGolden.rows["ce.tail_derived_chunk_size.differs"],
                       "表里没有尾块那一格，说明表版本旧于 12-22")
    }

    /// 这一格本该被拒。**具体报哪一条错不重要**（截断可能先撞长度复核，也可能先撞 tag），
    /// 重要的是绝不能"成功解出一张错图"——那比报错糟得多，家长会在相册里看到孩子没拍过的东西。
    private func assertRejected(_ blob: Data, _ what: String) {
        if case .success = QgphCodec.open(fileKey: fk, blob: .init(blob)) {
            XCTFail("\(what)：这一格本该被拒，但它解开了")
        }
    }
}
