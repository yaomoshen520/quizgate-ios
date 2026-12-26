import Foundation
import CryptoKit
import Sodium

public enum FamilyPairing {
    public enum Failure: Error { case storage, invalidEnvelope, wrongDevice }
    public enum Status {
        case waiting(String, String)
        case available(SymmetricKey)
    }

    public static func fingerprint(dh: Data, signing: Data) -> String {
        let hex = QgCrypto.hex(QgCrypto.sha256([dh, signing]))
        return stride(from: 0, to: 16, by: 4).map { String(hex.dropFirst($0).prefix(4)) }.joined(separator: "-")
    }

    public static func open(_ envelope: Quizgate_CipherEnvelope, keys: DeviceKeyStore.Keys) throws -> SymmetricKey {
        guard envelope.alg == "x25519-sealedbox", envelope.keyVersion == 1, envelope.ct.count == 80,
              envelope.nonce.isEmpty, envelope.aad.isEmpty,
              let raw = Sodium().box.open(anonymousCipherText: Array(envelope.ct),
                    recipientPublicKey: Array(keys.dhPublic), recipientSecretKey: Array(keys.dhPrivate)),
              raw.count == 32 else { throw Failure.invalidEnvelope }
        return SymmetricKey(data: raw)
    }

    public static func collection(_ contract: Quizgate_Contract, family: SymmetricKey) -> SymmetricKey? {
        let env = contract.collectionKeyCt
        let aad = Data("qg-ck-v1|\(contract.childID)".utf8)
        guard !contract.childID.isEmpty, env.alg == "xchacha20poly1305-ietf", env.keyVersion == 1,
              env.aad == aad, env.ct.count == 48,
              let key = QgCrypto.xchachaDecrypt(key: family, nonce: env.nonce, ciphertextAndTag: env.ct, aad: aad)
        else { return nil }
        return SymmetricKey(data: key)
    }

    // Read the server state first. Polling must never reset an approved or revoked device.
    @MainActor
    public static func prepare(api: QuizGateAPI, token: String, store: DeviceKeyStore) async throws -> String {
        if store.load() == nil {
            guard store.storeIfAbsent(DeviceKeyStore.generate()) else { throw Failure.storage }
        }
        guard let keys = store.load() else { throw Failure.storage }
        let fp = fingerprint(dh: keys.dhPublic, signing: keys.signPublic)
        var request = Quizgate_RegisterDeviceKeysRequest()
        request.keys.dhPubKey = keys.dhPublic
        request.keys.signPubKey = keys.signPublic
        request.keys.keyFp = fp
        let result = try await api.post("family/prepare", token: token, request: request,
                                        reply: Quizgate_RegisterDeviceKeysReply.self)
        guard result.pendingApproval, !result.deviceID.isEmpty, result.keyFp == fp,
              store.saveDeviceId(result.deviceID), store.saveCode(result.pairCode) else { throw Failure.wrongDevice }
        return result.pairCode + "-" + fp.replacingOccurrences(of: "-", with: "")
    }

    @MainActor
    public static func refresh(api: QuizGateAPI, token: String, store: DeviceKeyStore) async throws -> Status {
        let state = try await api.post("family/key-status", token: token, request: Quizgate_FamilyDevice(),
                                       reply: Quizgate_FamilyDevice.self)
        guard !state.deviceID.isEmpty, state.state != "REVOKED" else { throw Failure.wrongDevice }
        if store.load() == nil {
            guard state.state == "NEW", store.storeIfAbsent(DeviceKeyStore.generate()) else { throw Failure.storage }
        }
        guard let keys = store.load() else { throw Failure.storage }
        let fp = fingerprint(dh: keys.dhPublic, signing: keys.signPublic)
        if state.state == "NEW" || state.state == "EXPIRED" {
            var request = Quizgate_RegisterDeviceKeysRequest()
            request.keys.dhPubKey = keys.dhPublic
            request.keys.signPubKey = keys.signPublic
            request.keys.keyFp = fp
            let result = try await api.post("family/pair-device", token: token, request: request,
                                            reply: Quizgate_RegisterDeviceKeysReply.self)
            guard result.pendingApproval, result.deviceID == state.deviceID, result.keyFp == fp,
                  store.saveDeviceId(result.deviceID), store.saveCode(result.pairCode) else { throw Failure.wrongDevice }
            return .waiting(result.pairCode, fp)
        }
        guard state.keyFp == fp else { throw Failure.wrongDevice }
        if state.state == "PENDING" { return .waiting(store.deviceId() == state.deviceID ? (store.pairCode() ?? "") : "", fp) }
        guard state.state == "ACTIVE", store.saveDeviceId(state.deviceID) else { throw Failure.wrongDevice }
        let env = try await api.post("family/envelope", token: token, request: Quizgate_FamilyDevice(),
                                     reply: Quizgate_CipherEnvelope.self)
        return .available(try open(env, keys: keys))
    }
}
