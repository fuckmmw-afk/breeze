import AppKit
import SwiftUI

enum Theme {
    static let accent = Color(light: 0x007AFF, dark: 0x0A84FF)
    static let accentDeep = Color(light: 0x0062E6, dark: 0x0A6CFF)
    static let accentSoft = Color(light: 0x5AA9FF, dark: 0x4A9DFF)

    static let card = Color(light: 0xFFFFFF, dark: 0x1C2230)
    static let tint = Color(light: 0xE8F1FF, dark: 0x16263F)
    static let label = Color(light: 0x0B1A33, dark: 0xF2F5FA)
    static let secondaryLabel = Color(light: 0x7A8496, dark: 0x8B95A7)
    static let pageTop = Color(light: 0xE3EEFF, dark: 0x0F1A2C)
    static let page = Color(light: 0xF4F7FC, dark: 0x10141B)

    static let good = Color(light: 0x34C759, dark: 0x30D158)
    static let fair = Color(light: 0xFF9F0A, dark: 0xFFB340)
    static let bad = Color(light: 0xFF3B30, dark: 0xFF453A)

    static var accentGradient: LinearGradient {
        LinearGradient(colors: [accentSoft, accent, accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func latencyColor(_ ms: Int) -> Color {
        if ms < 0 { return bad }
        if ms < 300 { return good }
        if ms < 800 { return fair }
        return bad
    }

    static func color(for group: RouteGroup) -> Color {
        switch group {
        case .russia: return Color(light: 0xE5484D, dark: 0xFF6369)
        case .direct: return good
        case .block: return Color(light: 0x6E7787, dark: 0x8B95A7)
        case .vpn: return accent
        }
    }

    static func icon(for group: RouteGroup) -> String {
        switch group {
        case .russia: return "flag.fill"
        case .direct: return "arrow.right"
        case .block: return "nosign"
        case .vpn: return "lock.shield.fill"
        }
    }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// Soft blue-white page background.
struct PageBackground: View {
    var body: some View {
        LinearGradient(colors: [Theme.pageTop, Theme.page], startPoint: .top, endPoint: .center)
            .ignoresSafeArea()
    }
}

extension View {
    func card(padding: CGFloat = 18, radius: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Theme.card)
                    .shadow(color: .black.opacity(0.06), radius: 10, y: 4)
            )
    }
}

struct FlagBadge: View {
    let flag: String?
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            Circle().fill(Theme.tint)
            if let flag {
                Text(flag).font(.system(size: size * 0.55))
            } else {
                Image(systemName: "globe")
                    .font(.system(size: size * 0.42, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
        }
        .frame(width: size, height: size)
    }
}

struct IconTile: View {
    let systemName: String
    var color: Color = Theme.accent
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(color.gradient))
    }
}

struct LatencyBadge: View {
    let latency: Int?
    var testing = false

    var body: some View {
        Group {
            if testing {
                ProgressView().controlSize(.small).scaleEffect(0.7)
            } else if let latency {
                Text(latency < 0 ? "—" : "\(latency) мс")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.latencyColor(latency))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Theme.latencyColor(latency).opacity(0.13)))
            }
        }
        .frame(minWidth: 60, alignment: .trailing)
    }
}

struct GroupChip: View {
    let group: RouteGroup

    var body: some View {
        Text(group.shortTitle)
            .font(.caption2.weight(.bold))
            .foregroundStyle(Theme.color(for: group))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.color(for: group).opacity(0.14)))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accentGradient))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

enum Format {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .binary)
    }

    static func speed(_ value: Int64) -> String {
        "\(bytes(value))/с"
    }

    static func duration(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: .now)
    }

    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "d MMMM yyyy"
        return formatter.string(from: date)
    }

    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm:ss" : "d MMM HH:mm"
        return formatter.string(from: date)
    }
}

/// Floating message at the bottom of the window.
struct ToastOverlay: View {
    @EnvironmentObject private var state: MacState

    var body: some View {
        VStack {
            Spacer()
            if let toast = state.toast {
                Text(toast)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
    }
}
