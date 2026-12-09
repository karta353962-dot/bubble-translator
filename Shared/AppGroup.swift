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

    /// 診斷用：描述檔授予的 group，以及每個候選 ID 是否拿得到容器。
    private(set) static var profileGroups: [String] = []
    private(set) static var probeResults: [(id: String, ok: Bool)] = []
    private(set) static var profileFound = false

    private static func resolveIdentifier() -> String {
        let declared = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String
            ?? "group.com.kfansg86.bubbletranslator"
        let info = ProvisioningProfile.read()
        profileFound = info.found
        profileGroups = info.groups

        // 候選順序：與宣告相同 → 包含宣告字串（側載工具改寫）→ 其他授予的 → 宣告值本身
        var candidates: [String] = []
        if profileGroups.contains(declared) { candidates.append(declared) }
        candidates += profileGroups.filter { $0 != declared && ($0.contains(declared) || declared.contains($0)) }
        candidates += profileGroups.filter { !candidates.contains($0) }
        if !candidates.contains(declared) { candidates.append(declared) }

        let fm = FileManager.default
        probeResults = candidates.map { ($0, fm.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil) }
        if let hit = probeResults.first(where: { $0.ok }) {
            source = profileGroups.contains(hit.id) ? "embedded.mobileprovision" : "Info.plist"
            return hit.id
        }
        source = profileFound ? "描述檔有 \(profileGroups.count) 個 group，皆不可用" : "找不到描述檔"
        return candidates.first ?? declared
    }

    /// 顯示在測試頁的一段診斷文字。
    static var diagnostics: String {
        _ = identifier  // 確保已解析
        var lines = ["來源：\(source)", "Bundle：\(Bundle.main.bundleIdentifier ?? "?")"]
        lines.append("描述檔：\(profileFound ? "有" : "無")，授予 group：\(profileGroups.isEmpty ? "（無）" : profileGroups.joined(separator: ", "))")
        for p in probeResults { lines.append("\(p.ok ? "✓" : "✗") \(p.id)") }
        return lines.joined(separator: "\n")
    }
}

enum ProvisioningProfile {
    /// 從 embedded.mobileprovision（CMS 包裝的 plist）取出 application-groups。
    static func applicationGroups() -> [String]? {
        let groups = read().groups
        return groups.isEmpty ? nil : groups
    }

    /// found：bundle 內有可解析的描述檔；groups：其中授予的具體 group（排除萬用字元）。
    static func read() -> (found: Bool, groups: [String]) {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any]
        else { return (false, []) }

        let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
        let groups = entitlements["com.apple.security.application-groups"] as? [String] ?? []
        return (true, groups.filter { !$0.contains("*") })
    }
}
