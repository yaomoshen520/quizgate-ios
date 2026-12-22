import Foundation
import CryptoKit

/// 一张封好的照片怎么走完"登记 → 灌字节 → 提交打卡"这三步。
///
/// 顺序不能换：登记之后 `file_id` 在服务端就和摘要、块数焊死了，同一 id 换内容会被当场拒（§5.3 那条
/// "服务端换图家长能发现"的服务端半侧）。而提交必须最后做——它带的是 `blob_id`，
/// 中间任何一步失败都宁可留一张 LIVE 的孤儿密文等 TTL 收，也不要留一条指向空气的打卡。
public enum FamilySubmit {

    public enum Failure: Error, Equatable {
        case keyUnavailable
        case rejected(String)
    }

    /// `deviceId` 用服务端 `submitter_device_id` 那一格的字符串形态：家长端重建 sigMsg 时
    /// 读到的就是它，两边写错任何一格，验签当场废。
    public static func submit(sealed: FamilyPhoto.Sealed, contractId: String, seq: Int,
                              deviceId: String, api: QuizGateAPI, token: String,
                              keys: DeviceKeyStore.Keys) async throws -> String {
        guard let sign = QgSign.KeyPair(pkcs8: keys.signPkcs8) else { throw Failure.keyUnavailable }
        let photo = try await register(sealed: sealed, contractId: contractId, kind: "PHOTO", api: api, token: token)
        try await api.putBlob(photo.uploadPath, token: token, body: sealed.blob)

        var request = Quizgate_CreateCheckinRequest()
        request.contractID = contractId
        request.seq = UInt32(seq)
        request.blobID = photo.blobId
        request.capturedAtMs = sealed.capturedAtMs
        request.fkCt = envelope(signed: sealed, contractId: contractId)
        let message = QgphCodec.checkinMessage(contractId: contractId, seq: seq,
                                               cipherSha256Hex: sealed.cipherSha256,
                                               thumbCipherSha256Hex: "",
                                               capturedAtMs: request.capturedAtMs, deviceId: deviceId)
        guard let signature = sign.signature(for: message), signature.count == QgSign.signatureBytes else {
            throw Failure.keyUnavailable
        }
        request.submitSig = signature
        let reply = try await api.post("family/checkin/create", token: token, request: request,
                                       reply: Quizgate_CreateCheckinReply.self)
        guard reply.created else { throw Failure.rejected(reply.message) }
        return reply.message
    }

    /// CipherEnvelope 的 fk_ct 三格。`aad` 是**给对端看的说明**，真正参与 AEAD 的那串字节
    /// 由 `QgphCodec.fkAad` 算，两边都从同一份规则出，避免"信封里写的 AAD 和实际用的不一样"。
    public static func envelope(signed: FamilyPhoto.Sealed, contractId: String) -> Quizgate_CipherEnvelope {
        var out = Quizgate_CipherEnvelope()
        out.alg = "xchacha20poly1305-ietf"
        out.nonce = Data(signed.wrapNonce)
        out.ct = Data(signed.wrapCt)
        out.aad = Data(QgphCodec.fkAad(contractId: contractId, fileId: signed.fileId))
        out.keyVersion = 1
        return out
    }

    private struct Registered {
        var blobId: String
        var uploadPath: String
    }

    private static func register(sealed: FamilyPhoto.Sealed, contractId: String, kind: String,
                                 api: QuizGateAPI, token: String) async throws -> Registered {
        var request = Quizgate_RegisterPhotoRequest()
        request.contractID = contractId
        request.fileID = QgCrypto.hex(sealed.fileId)
        request.kind = kind
        request.chunkCount = UInt32(sealed.chunkCount)
        request.cipherSize = UInt64(sealed.fileSize)
        request.cipherSha256 = sealed.cipherSha256
        let reply = try await api.post("family/photo/register", token: token, request: request,
                                       reply: Quizgate_RegisterPhotoReply.self)
        let path = "family/blob/\(request.fileID)"
        guard reply.created, !reply.blobID.isEmpty, reply.uploadURL == "/api/device/\(path)" else {
            throw Failure.rejected(reply.message)
        }
        return Registered(blobId: reply.blobID, uploadPath: path)
    }
}
