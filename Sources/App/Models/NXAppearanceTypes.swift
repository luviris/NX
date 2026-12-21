import Foundation
import SwiftUI

enum AppThemeAccent: String, CaseIterable, Codable, Identifiable {
    case blue = "经典蓝"
    case emerald = "翡翠绿"
    case amber = "琥珀橙"
    case rose = "绯红"
    case indigo = "靛紫"
    case monochrome = "极简黑白"

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .blue: return Color(red: 0.11, green: 0.61, blue: 0.94)
        case .emerald: return Color(red: 0.06, green: 0.72, blue: 0.51)
        case .amber: return Color(red: 0.96, green: 0.62, blue: 0.04)
        case .rose: return Color(red: 0.96, green: 0.25, blue: 0.37)
        case .indigo: return Color(red: 0.49, green: 0.36, blue: 0.96)
        case .monochrome: return Color.primary
        }
    }

    var hexString: String {
        switch self {
        case .blue: return "#1d9bf0"
        case .emerald: return "#10b981"
        case .amber: return "#f59e0b"
        case .rose: return "#f43f5e"
        case .indigo: return "#7c5cf6"
        case .monochrome: return "#71767b"
        }
    }
}

enum AppColorSchemePreference: String, CaseIterable, Codable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
