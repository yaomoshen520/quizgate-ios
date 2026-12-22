import Foundation
import Security
import CryptoKit

/// 孩子机的家庭钥匙落盘：签名私钥、DH 私钥、批准后才拿到的 FMK。
///
/// 刻意用 Keychain 而不是 App Group 的 UserDefaults：**这三个扩展都不该能替孩子签名**。
/// 放进 group 等于把"这张图确实是这台机拍的"那句话交给一个能读能写的共享目录，
/// 而 §5.3 那枚签名存在的唯一理由就是防服务端换图——写在这里就必须只能由主 App 读到。
/// `AfterFirstUnlockThisDeviceOnly` 两半各有用处：重启后心跳还要能读（ThisDeviceOnly 不给跨设备恢复），
/// 每次重启后需要先解锁一次。
public final class DeviceKeyStore {

    public struct Keys: Equatable, Codable {
        public var signPkcs8: Data
        public var dhPrivate: Data
        public var dhPublic: Data
        public var signPublic: Data
    }

    private let service: String
    private let account = "family-v1"

    public init(service: String = "\(Bundle.main.bundleIdentifier ?? "com.qiyuan.quizstar").family") {
        self.service = service
    }

    // MARK: 读写

    public func load() -> Keys? {
        if let data = read(Data.self, for: account) {
            return try? JSONDecoder().decode(Keys.self, from: data)
        }
        guard let sign = read(Data.self, for: "sign"), let dh = read(Data.self, for: "dh.priv"),
              let dhPublic = read(Data.self, for: "dh.pub"), let signPublic = read(Data.self, for: "sign.pub")
        else { return nil }
        return Keys(signPkcs8: sign, dhPrivate: dh, dhPublic: dhPublic, signPublic: signPublic)
    }

    /// 只在第一次配对时写。已存在就不覆盖——覆盖等于让"重装"悄悄换掉签名钥匙，
    /// 而家长端看到的还是同一个 device_id，那正是 §5.3 要挡住的那一格。
    @discardableResult
    public func storeIfAbsent(_ keys: Keys) -> Bool {
        guard load() == nil, let data = try? JSONEncoder().encode(keys) else { return false }
        for name in ["sign", "dh.priv", "dh.pub", "sign.pub"] {
            guard SecItemCopyMatching(item(name) as CFDictionary, nil) == errSecItemNotFound else { return false }
        }
        var query = item(account)
        query[kSecValueData as String] = data
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    public func saveFmk(_ fmk: Data) { write(fmk, for: "fmk") }

    /// 服务端那串数字 id（配对回包给的）。§5.3 摘要里 deviceId 这一格只能由它重建，
    /// 拿不到就等于每条提交都验签失败——所以它和钥匙同层存放，而不是塞进 App Group。
    @discardableResult
    public func saveDeviceId(_ id: String) -> Bool { write(Data(id.utf8), for: "device.id") }

    func saveCode(_ code: String) -> Bool { write(Data(code.utf8), for: "pair.code") }
    func pairCode() -> String? { read(Data.self, for: "pair.code").flatMap { String(data: $0, encoding: .utf8) } }

    public func deviceId() -> String? {
        read(Data.self, for: "device.id").flatMap { String(data: $0, encoding: .utf8) }
    }

    public func fmk() -> Data? { read(Data.self, for: "fmk") }

    public func clear() {
        for key in [account, "sign", "dh.priv", "dh.pub", "sign.pub", "fmk", "device.id", "pair.code"] {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: service,
                           kSecAttrAccount as String: key] as CFDictionary)
        }
    }

    /// 生成并落盘两把钥匙。DH 那把用 `Curve25519.KeyAgreement.PrivateKey(rawRepresentation:)` 的
    /// 反方向（随机生成后取 32 字节），FMK 解出来后走 sealed box——仅接收当前设备的信封。
    public static func generate() -> Keys {
        let signing = QgSign.KeyPair()
        let agreement = Curve25519.KeyAgreement.PrivateKey()
        return Keys(signPkcs8: signing.pkcs8,
                    dhPrivate: agreement.rawRepresentation,
                    dhPublic: agreement.publicKey.rawRepresentation,
                    signPublic: signing.publicRaw)
    }

    // MARK: 内部：一枚 Keychain 项只装 Data，别的类型一律在调用方转

    private func item(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key,
         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    }

    private func write(_ data: Data, for key: String) -> Bool {
        var query = item(key)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        query[kSecValueData as String] = data
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    private func read<T>(_ type: T.Type, for key: String) -> T? {
        var query = item(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return data as? T
    }
}
