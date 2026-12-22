import SwiftUI

enum CourseTint: String, CaseIterable, Codable, Identifiable {
    case green, blue, cyan, indigo, lilac, peach, rose, pink, ochre, graphite

    static let selectable = allCases.filter { $0 != .graphite }

    var id: Self { self }

    var title: String {
        switch self {
        case .green: "浅绿"
        case .blue: "天蓝"
        case .cyan: "湖青"
        case .indigo: "靛蓝"
        case .lilac: "浅紫"
        case .peach: "浅橙"
        case .rose: "玫粉"
        case .pink: "樱粉"
        case .ochre: "浅黄"
        case .graphite: "黑白"
        }
    }

    var fill: Color { Color(rgb: swatch.fill) }
    var band: Color { Color(rgb: swatch.band) }
    var ink: Color { Color(rgb: swatch.ink) }
    var marker: Color { Color(rgb: swatch.marker) }

    private var swatch: (fill: UInt32, band: UInt32, ink: UInt32, marker: UInt32) {
        switch self {
        case .green: (0xF1F7F4, 0xC7DED5, 0x315D50, 0x78988B)
        case .blue: (0xF0F5FB, 0xC7D8EC, 0x354F73, 0x7389A6)
        case .cyan: (0xEEF7F8, 0xBFDDE0, 0x285962, 0x71979D)
        case .indigo: (0xF1F3FB, 0xC8CEEC, 0x434F80, 0x7E88B3)
        case .lilac: (0xF6F3FA, 0xDBD1E8, 0x5D4779, 0x9186AA)
        case .peach: (0xFBF5EF, 0xEAD6C1, 0x744E2D, 0xB49376)
        case .rose: (0xFAF1F2, 0xE9C8CD, 0x793E4A, 0xB98289)
        case .pink: (0xFBF2F8, 0xE9CBDE, 0x783E68, 0xAB789B)
        case .ochre: (0xFAF7EB, 0xEADFAF, 0x675423, 0xAC9459)
        case .graphite: (0xF5F5F5, 0xD4D4D4, 0x323232, 0x858585)
        }
    }
}

private extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255,
                  green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}
