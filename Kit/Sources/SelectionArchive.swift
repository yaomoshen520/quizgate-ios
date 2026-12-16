import Foundation
import FamilyControls

/// FamilyActivitySelection 的归档。
///
/// 里面的 ApplicationToken / CategoryToken 是**不透明**的：不能转成 bundle id，
/// 不能传到后端再传回来，也不能指望换台设备还能解。所以家长选 App 这一步
/// 必须在孩子这台机器上跑一次，之后只在本机原样存、原样还原。
///
/// 归档格式只有 Codable 这一条路，理由见 `encode` 上那段——别再去试 keyed 归档。
public enum SelectionArchive {

    /// 只能用 Codable。
    ///
    /// 试过 `NSKeyedArchiver` 吗：试过，编不过 —— CI 报
    /// 「`unarchivedObject(ofClass:from:)` requires that 'FamilyActivitySelection' inherit from 'NSObject'」。
    /// 也就是说它在 Swift 里是个 **struct**，不是那套 NSObject + NSSecureCoding 的对象，
    /// 归档只有 Codable 这一条路。所以"存了再取回来会不会变形"这一格，
    /// 只能靠落盾时报"代号来自内存还是来自归档"来判，别指望换归档格式绕过去。
    public static func encode(_ selection: FamilyActivitySelection) -> Data? {
        try? JSONEncoder().encode(selection)
    }

    /// 解不出来回 nil，绝不抛、绝不强解包。
    /// 调用方拿到 nil 的正确反应是「保持盾牌现状 + 记 fault」，不是清盾。
    public static func decode(_ data: Data?) -> FamilyActivitySelection? {
        guard let data, !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(FamilyActivitySelection.self, from: data)
    }

    public static func isEmpty(_ selection: FamilyActivitySelection) -> Bool {
        selection.applicationTokens.isEmpty
            && selection.categoryTokens.isEmpty
            && selection.webDomainTokens.isEmpty
    }
}