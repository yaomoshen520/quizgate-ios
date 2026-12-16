import Foundation
import FamilyControls

/// FamilyActivitySelection 的归档。
///
/// 里面的 ApplicationToken / CategoryToken 是**不透明**的：不能转成 bundle id，
/// 不能传到后端再传回来，也不能指望换台设备还能解。所以家长选 App 这一步
/// 必须在孩子这台机器上跑一次，之后只在本机原样存、原样还原。
///
/// 用 Codable 而不是 NSKeyedArchiver：社区两种写法都有，Codable 更短且失败可捕获。
public enum SelectionArchive {

    /// 归档优先走 `NSKeyedArchiver`。
    ///
    /// 为什么换：12-16 22:23 真机把最后一格分死了 —— 同一个进程、同一个 store、
    /// 同一个形状，`.all(except: [])`（一个代号都不填）系统收下并且真把孩子拦了 3 秒，
    /// 而 `.all(except: 我们存过再取回来的那枚代号)` 回读是空。
    /// 也就是说墙不在签名上，在**这枚代号被我们往返了一次**这件事上。
    /// 令牌是不透明对象，Codable 那版只留下 `{"data": …}`，能不能等价还原没有凭据；
    /// `FamilyActivitySelection` 自己就是 NSSecureCoding，走苹果那条路才是原样。
    public static func encode(_ selection: FamilyActivitySelection) -> Data? {
        if let keyed = try? NSKeyedArchiver.archivedData(
            withRootObject: selection, requiringSecureCoding: true) {
            return keyed
        }
        return try? JSONEncoder().encode(selection)
    }

    /// 解不出来回 nil，绝不抛、绝不强解包。
    /// 调用方拿到 nil 的正确反应是「保持盾牌现状 + 记 fault」，不是清盾。
    public static func decode(_ data: Data?) -> FamilyActivitySelection? {
        guard let data, !data.isEmpty else { return nil }
        if let keyed = try? NSKeyedUnarchiver.unarchivedObject(
            ofClass: FamilyActivitySelection.self, from: data) {
            return keyed
        }
        // 老 payload 是 JSON 那一版，必须还能解：否则升级当天，所有已经配好的设备
        // 都会变成"没选过 App"，闸门直接掉地。
        return try? JSONDecoder().decode(FamilyActivitySelection.self, from: data)
    }

    public static func isEmpty(_ selection: FamilyActivitySelection) -> Bool {
        selection.applicationTokens.isEmpty
            && selection.categoryTokens.isEmpty
            && selection.webDomainTokens.isEmpty
    }
}