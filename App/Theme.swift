import SwiftUI
import UIKit

// MARK: - 外觀主題（只影響 App 內介面；實際懸浮字幕的外觀不受影響）

/// App 外觀主題。要新增主題：加一個 case，並在 `palette` 補一組顏色即可。
enum AppTheme: String, CaseIterable, Identifiable {
    case mist      // 霧紫奶白（預設）
    case glacier   // 冰川霧藍
    case peach     // 蜜桃奶杏
    case sage      // 鼠尾草綠

    static let storageKey = "appTheme"
    static let `default` = AppTheme.mist

    var id: String { rawValue }

    var name: String {
        switch self {
        case .mist: return "霧紫奶白"
        case .glacier: return "冰川霧藍"
        case .peach: return "蜜桃奶杏"
        case .sage: return "鼠尾草綠"
        }
    }

    /// 每個顏色都是「淺色模式 / 深色模式」一組，深色模式維持可讀性。
    var palette: ThemePalette {
        switch self {
        case .mist:
            return ThemePalette(background: .dyn(0xF7F5FA, 0x15131A), card: .dyn(0xFFFFFF, 0x221F29),
                                accent: .dyn(0x8B79BE, 0xA796D6), accentSoft: .dyn(0xEAE4F4, 0x2E2840),
                                text: .dyn(0x30293D, 0xEDE9F3), textSecondary: .dyn(0x7F798A, 0x9C96A6),
                                preview: .dyn(0x30293D, 0x0F0D14), stop: .dyn(0xC77891, 0xD58AA2))
        case .glacier:
            return ThemePalette(background: .dyn(0xF3F7FA, 0x12161B), card: .dyn(0xFFFFFF, 0x1D232A),
                                accent: .dyn(0x5B86B6, 0x7FA6D3), accentSoft: .dyn(0xDFEAF5, 0x233142),
                                text: .dyn(0x29394D, 0xE8EEF4), textSecondary: .dyn(0x6F7D8D, 0x8E9AA8),
                                preview: .dyn(0x29394D, 0x0C1117), stop: .dyn(0xC77983, 0xD48B94))
        case .peach:
            return ThemePalette(background: .dyn(0xFCF7F3, 0x1A1513), card: .dyn(0xFFFFFF, 0x26201D),
                                accent: .dyn(0xC08372, 0xD9A090), accentSoft: .dyn(0xF4E3DC, 0x3A2C27),
                                text: .dyn(0x58443D, 0xF3EAE6), textSecondary: .dyn(0x8A7A73, 0xA49690),
                                preview: .dyn(0x423532, 0x120E0C), stop: .dyn(0xBD6574, 0xCE7A88))
        case .sage:
            return ThemePalette(background: .dyn(0xF4F7F3, 0x131714), card: .dyn(0xFFFFFF, 0x1E2420),
                                accent: .dyn(0x6E8E7A, 0x8FB09B), accentSoft: .dyn(0xE1EBE3, 0x26332B),
                                text: .dyn(0x34473B, 0xE7EEE9), textSecondary: .dyn(0x74837A, 0x8E9B92),
                                preview: .dyn(0x2D3931, 0x0D110E), stop: .dyn(0xBD7D83, 0xCF8E94))
        }
    }
}

/// 主題的共用設計變數（顏色＋圓角、間距）。畫面只讀這裡，不直接寫色碼。
struct ThemePalette {
    let background: Color      // 全頁背景
    let card: Color            // 功能卡片
    let accent: Color          // 主色／主要按鈕
    let accentSoft: Color      // 淡色輔助背景
    let text: Color            // 主要文字
    let textSecondary: Color   // 次要文字
    let preview: Color         // 字幕預覽框外框底色
    let stop: Color            // 停止翻譯按鈕

    var border: Color { text.opacity(0.08) }
    var onAccent: Color { .white }

    // 語意色：不隨主題改變
    static let success = Color.dyn(0x4E946C, 0x6DB58A)
    static let warning = Color.dyn(0xC28A2E, 0xE0AC52)
    static let danger = Color.dyn(0xC0574F, 0xE07A72)
    static let idle = Color.dyn(0x8E8A94, 0x8E8A94)

    // 共用尺寸
    static let cardRadius: CGFloat = 18
    static let controlRadius: CGFloat = 12
    static let pagePadding: CGFloat = 20
    static let buttonHeight: CGFloat = 52
}

extension Color {
    /// 淺色／深色模式各一個色碼
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

// MARK: - 共用元件

/// 按下時輕微縮放＋變淡
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// 設定頁左側的小圖示：主題色線條圖示＋淡色底
struct ThemeIcon: View {
    let systemName: String
    let palette: ThemePalette

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(palette.accent)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.accentSoft))
    }
}

struct ThemeRowLabel: View {
    let title: String
    let systemName: String
    let palette: ThemePalette

    var body: some View {
        HStack(spacing: 12) {
            ThemeIcon(systemName: systemName, palette: palette)
            Text(title)
        }
    }
}

/// 主題色的分段選擇器（系統 Segmented 無法換選中色）
struct ThemedSegmented<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    let palette: ThemePalette
    var disabled = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let selected = option.value == selection
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? palette.onAccent : palette.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(selected ? palette.accent : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: ThemePalette.controlRadius, style: .continuous)
                        .fill(palette.accentSoft))
        .opacity(disabled ? 0.55 : 1)
        .disabled(disabled)
    }
}

/// 狀態標籤：圓點＋文字（不只靠顏色）
struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.subheadline.weight(.medium)).foregroundStyle(color)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(color.opacity(0.14)))
    }
}

// MARK: - 主題選擇頁

struct ThemePickerView: View {
    @Binding var selection: String

    var body: some View {
        let current = AppTheme(rawValue: selection) ?? .default
        let p = current.palette
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)],
                      spacing: 14) {
                ForEach(AppTheme.allCases) { theme in
                    ThemeCard(theme: theme, selected: theme == current)
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.25)) { selection = theme.rawValue }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(theme == current ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(ThemePalette.pagePadding)
            Text("只會改變 App 內的配色；實際顯示在其他 App 上的懸浮字幕不受影響。")
                .font(.footnote)
                .foregroundStyle(p.textSecondary)
                .padding(.horizontal, ThemePalette.pagePadding)
        }
        .background(p.background.ignoresSafeArea())
        .navigationTitle("主題配色")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 主題預覽卡：簡易的 App 縮圖
private struct ThemeCard: View {
    let theme: AppTheme
    let selected: Bool

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(p.text).frame(width: 46, height: 7)
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.preview)
                    .frame(height: 40)
                    .overlay(alignment: .leading) {
                        VStack(alignment: .leading, spacing: 4) {
                            RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 52, height: 4)
                            RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.45)).frame(width: 36, height: 4)
                        }
                        .padding(.leading, 8)
                    }
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(p.accentSoft).frame(height: 14)
                Capsule().fill(p.accent).frame(height: 16)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.background))

            HStack {
                HStack(spacing: 4) {
                    Circle().fill(p.accent).frame(width: 10, height: 10)
                    Circle().fill(p.accentSoft).frame(width: 10, height: 10)
                    Circle().fill(p.stop).frame(width: 10, height: 10)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(p.accent)
                }
            }
            Text(theme.name).font(.subheadline.weight(.semibold)).foregroundStyle(p.text)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(p.card))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(selected ? p.accent : p.border, lineWidth: selected ? 2 : 1)
        )
    }
}
