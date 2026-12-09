import Foundation

/// App Group 解析。
/// 側載工具（Sideloadly / AltStore）重新簽署時可能改寫 App Group ID，
/// 所以優先從 bundle 內的 embedded.mobileprovision 讀取「實際被授予」的 group，
/// 讀不到才使用 Info.plist 的 AppGroupIdentifier。
enum AppGroup {
    static let identifier: String = resolveIdentifier()

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    static var isAvailable: Bool { containerURL != nil }

    /// 主 App 與擴充程式共用的 UserDefaults（只放小型旗標與設定）。
    static let defaults: UserDefaults = UserDefaults(suiteName: identifier) ?? .standard

    /// 解析來源，寫入日誌供除錯。
    private(set) static var source = "unresolved"

    private static func resolveIdentifier() -> String {
        let declared = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String
        if let granted = ProvisioningProfile.applicationGroups(), !granted.isEmpty {
            source = "embedded.mobileprovision"
            if let declared, granted.contains(declared) { return declared }
            // 側載工具改寫後的 ID 通常仍包含原本的 ID 字串
            if let declared, let match = granted.first(where: { $0.contains(declared) || declared.contains($0) }) {
                return match
            }
            return granted[0]
        }
        source = "Info.plist"
        return declared ?? "group.com.kfansg86.bubbletranslator"
    }
}

enum ProvisioningProfile {
    /// 從 embedded.mobileprovision（CMS 包裝的 plist）取出 application-groups。
    static func applicationGroups() -> [String]? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }

        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else { return nil }

        let concrete = groups.filter { !$0.contains("*") }
        return concrete.isEmpty ? nil : concrete
    }
}
