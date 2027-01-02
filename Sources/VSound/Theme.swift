import AppKit
import MusicCore
import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case amber, ocean, plum, claude, telegram, wechat

    var id: String { rawValue }
    var title: String {
        switch self {
        case .amber: "琥珀唱片"; case .ocean: "深海蓝"; case .plum: "紫夜霓虹"
        case .claude: "Claude 暖橙"; case .telegram: "Telegram 天蓝"; case .wechat: "微信翠绿"
        }
    }
    var lightAccent: Color {
        switch self {
        case .amber: Color(red: 0.61, green: 0.32, blue: 0.06)
        case .ocean: Color(red: 0.05, green: 0.36, blue: 0.48)
        case .plum: Color(red: 0.47, green: 0.23, blue: 0.65)
        case .claude: Color(red: 0.66, green: 0.26, blue: 0.15)
        case .telegram: Color(red: 0.02, green: 0.37, blue: 0.62)
        case .wechat: Color(red: 0.01, green: 0.41, blue: 0.24)
        }
    }

    var accent: Color {
        switch self {
        case .amber: Color(red: 0.94, green: 0.69, blue: 0.35)
        case .ocean: Color(red: 0.36, green: 0.73, blue: 0.91)
        case .plum: Color(red: 0.78, green: 0.52, blue: 0.94)
        case .claude: Color(red: 0.84, green: 0.47, blue: 0.34)
        case .telegram: Color(red: 0.16, green: 0.64, blue: 0.87)
        case .wechat: Color(red: 0.03, green: 0.76, blue: 0.38)
        }
    }
    var canvas: Color {
        switch self {
        case .amber: Color(red: 0.060, green: 0.078, blue: 0.105)
        case .ocean: Color(red: 0.055, green: 0.075, blue: 0.100)
        case .plum: Color(red: 0.082, green: 0.062, blue: 0.100)
        case .claude: Color(red: 0.106, green: 0.090, blue: 0.082)
        case .telegram: Color(red: 0.040, green: 0.080, blue: 0.110)
        case .wechat: Color(red: 0.040, green: 0.090, blue: 0.070)
        }
    }
    var sidebar: Color {
        switch self {
        case .amber: Color(red: 0.043, green: 0.059, blue: 0.082)
        case .ocean: Color(red: 0.040, green: 0.056, blue: 0.078)
        case .plum: Color(red: 0.058, green: 0.043, blue: 0.074)
        case .claude: Color(red: 0.082, green: 0.071, blue: 0.063)
        case .telegram: Color(red: 0.030, green: 0.060, blue: 0.090)
        case .wechat: Color(red: 0.030, green: 0.070, blue: 0.050)
        }
    }
    var surface: Color {
        switch self {
        case .amber: Color(red: 0.086, green: 0.118, blue: 0.160)
        case .ocean: Color(red: 0.085, green: 0.120, blue: 0.155)
        case .plum: Color(red: 0.125, green: 0.090, blue: 0.155)
        case .claude: Color(red: 0.160, green: 0.130, blue: 0.110)
        case .telegram: Color(red: 0.070, green: 0.140, blue: 0.190)
        case .wechat: Color(red: 0.070, green: 0.150, blue: 0.110)
        }
    }
    var elevated: Color {
        switch self {
        case .amber: Color(red: 0.116, green: 0.153, blue: 0.196)
        case .ocean: Color(red: 0.130, green: 0.175, blue: 0.220)
        case .plum: Color(red: 0.180, green: 0.125, blue: 0.215)
        case .claude: Color(red: 0.225, green: 0.175, blue: 0.145)
        case .telegram: Color(red: 0.100, green: 0.200, blue: 0.280)
        case .wechat: Color(red: 0.100, green: 0.220, blue: 0.160)
        }
    }
}

@Observable final class Theme {
    static let shared = Theme()
    private static let paletteKey = "vsound.appearance.theme"
    private static let lightKey = "vsound.appearance.light"

    var palette = AppTheme(rawValue: UserDefaults.standard.string(forKey: paletteKey) ?? "") ?? .amber {
        didSet { UserDefaults.standard.set(palette.rawValue, forKey: Self.paletteKey) }
    }
    var light = UserDefaults.standard.bool(forKey: lightKey) {
        didSet { UserDefaults.standard.set(light, forKey: Self.lightKey) }
    }

    static var colorScheme: ColorScheme { shared.light ? .light : .dark }
    static var canvas: Color { shared.light ? Color(red: 0.95, green: 0.955, blue: 0.965) : shared.palette.canvas }
    static var sidebar: Color { shared.light ? Color(red: 0.915, green: 0.925, blue: 0.94) : shared.palette.sidebar }
    static var surface: Color { shared.light ? .white : shared.palette.surface }
    static var elevated: Color { shared.light ? Color(red: 0.89, green: 0.91, blue: 0.93) : shared.palette.elevated }
    static var accent: Color { shared.light ? shared.palette.lightAccent : shared.palette.accent }
    static var text: Color { shared.light ? Color(white: 0.13) : Color(white: 0.93) }
    static var muted: Color {
        shared.light ? Color(red: 0.31, green: 0.37, blue: 0.44) : Color(red: 0.63, green: 0.69, blue: 0.76)
    }
    static var line: Color { shared.light ? Color.black.opacity(0.10) : Color.white.opacity(0.09) }
}

struct QuietButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Theme.sidebar : Color.primary)
            .padding(.horizontal, 17).padding(.vertical, 10)
            .background(prominent ? Theme.accent : Theme.elevated, in: RoundedRectangle(cornerRadius: 10))
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var active = false
    var size: CGFloat = 15
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium))
                .foregroundStyle(active ? Theme.accent : Color.secondary)
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

@MainActor private enum ArtworkCache {
    static let images = NSCache<NSString, NSImage>()
    static func image(at path: String) -> NSImage? {
        if let cached = images.object(forKey: path as NSString) { return cached }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        images.countLimit = 160
        images.setObject(image, forKey: path as NSString)
        return image
    }
}

struct CoverArt: View {
    var track: Track?
    var radius: CGFloat = 10
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
        GeometryReader { geometry in
            if let path = track?.artworkPath, let image = ArtworkCache.image(at: path) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: geometry.size.width, height: geometry.size.height).clipped()
            } else {
                let seed = track?.title.utf8.reduce(0) { ($0 + Int($1)) % 6 } ?? 0
                let shades: [Color] = [Color(red: 0.35, green: 0.26, blue: 0.18), Color(red: 0.22, green: 0.31, blue: 0.31),
                                       Color(red: 0.31, green: 0.23, blue: 0.30), Color(red: 0.22, green: 0.27, blue: 0.38),
                                       Color(red: 0.37, green: 0.24, blue: 0.21), Color(red: 0.29, green: 0.31, blue: 0.22)]
                ZStack {
                    LinearGradient(colors: [Theme.shared.palette.accent.opacity(0.83), shades[seed], Theme.shared.palette.sidebar],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Circle().fill(Theme.shared.palette.sidebar.opacity(0.78)).padding(geometry.size.width * 0.16)
                    Circle().stroke(Theme.shared.palette.accent.opacity(0.45), lineWidth: 1.5)
                        .padding(geometry.size.width * 0.25)
                    Circle().fill(Theme.shared.palette.accent).frame(width: geometry.size.width * 0.105)
                    Circle().fill(Theme.shared.palette.sidebar).frame(width: max(2, geometry.size.width * 0.035))
                    Rectangle().fill(.white.opacity(0.15))
                        .frame(width: geometry.size.width * 1.06, height: 1.5).rotationEffect(.degrees(-40))
                }
            }
        }
        .id(track?.id ?? "empty-artwork")
        .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: track?.id)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.white.opacity(0.06)))
        .accessibilityHidden(true)
    }
}

struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold, design: .monospaced))
            .tracking(2.5).foregroundStyle(Theme.accent)
    }
}
