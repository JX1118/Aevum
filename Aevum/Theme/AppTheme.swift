import SwiftUI
import UIKit

enum AppAppearance: String, CaseIterable {
    case light, dark, system

    static let key = "appAppearance"

    var title: String {
        switch self {
        case .light: "浅色模式"
        case .dark: "深色模式"
        case .system: "跟随系统"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }
}

struct AppTheme {
    var canvas: Color { Color(uiColor: .systemBackground) }
    var groupedCanvas: Color { Color(uiColor: .systemGroupedBackground) }
    var onInk: Color { Self.neutral(light: 1, dark: 0.08) }
    var badgeBackground: Color { Self.neutral(light: 0.19, dark: 0.87) }
    var badgeText: Color { onInk }
    var badgeBorder: Color { Self.neutral(light: 1, dark: 0.13) }
    var surface: Color { Self.neutral(light: 1, dark: 0.11) }
    var ink: Color { Color(uiColor: .label) }
    var muted: Color { Self.neutral(light: 0.38, dark: 0.68) }
    var line: Color { Self.neutral(light: 0.89, dark: 0.23) }
    var selection: Color { Self.neutral(light: 0.93, dark: 0.16) }
    var accent: Color { ink }

    private static func neutral(light: CGFloat, dark: CGFloat) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(white: traits.userInterfaceStyle == .dark ? dark : light, alpha: 1)
        })
    }
}

extension CourseTint {
    var appFill: Color {
        let light = UIColor(fill)
        var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        UIColor(marker).getRed(&red, green: &green, blue: &blue, alpha: nil)
        let dark = UIColor(red: 0.075 + red * 0.17, green: 0.075 + green * 0.17,
                           blue: 0.075 + blue * 0.17, alpha: 1)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    var appInk: Color {
        let color = UIColor(ink)
        var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        color.getRed(&red, green: &green, blue: &blue, alpha: nil)
        let light = UIColor(red: red * 0.83, green: green * 0.83, blue: blue * 0.83, alpha: 1)
        let dark = UIColor(band)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

struct GlassPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: configuration.isPressed)
    }
}

extension Date {
    func chinese(_ format: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = SchoolCalendar.calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = format
        return formatter.string(from: self)
    }
}

extension View {
    func agendaDetailPresentation(initiallyExpanded: Bool = false) -> some View {
        modifier(AgendaDetailPresentation(initiallyExpanded: initiallyExpanded))
    }
}

struct ScheduleSheetToolbarButton: ToolbarContent {
    let title: String
    let confirmation: Bool
    let sheetTouches: ScheduleSheetTouches?
    let action: () -> Void

    init(_ title: String, confirmation: Bool = false, sheetTouches: ScheduleSheetTouches? = nil,
         action: @escaping () -> Void) {
        self.title = title
        self.confirmation = confirmation
        self.sheetTouches = sheetTouches
        self.action = action
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: confirmation ? .confirmationAction : .cancellationAction) {
            Button(action: action) {
                Text(title)
                    .fontWeight(confirmation ? .semibold : .regular)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 44, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .fixedSize()
            .background {
                if let sheetTouches {
                    ScheduleSheetTapTarget(touches: sheetTouches, isCloseButton: true) {}
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

private struct AgendaDetailPresentation: ViewModifier {
    @State private var detent: PresentationDetent

    init(initiallyExpanded: Bool) {
        _detent = State(initialValue: initiallyExpanded ? .large : .medium)
    }

    func body(content: Content) -> some View {
        content.presentationDetents([.medium, .large], selection: $detent)
            .presentationDragIndicator(.visible)
    }
}

@MainActor
enum AppFeedback {
    static let key = "aevum.haptics"
    private static var last: TimeInterval = -1
    private static func allow() -> Bool {
        guard UserDefaults.standard.object(forKey: key) as? Bool != false,
              UIApplication.shared.applicationState == .active else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - last >= 0.11 else { return false }
        last = now
        return true
    }
    static func selection() {
        if allow() { UISelectionFeedbackGenerator().selectionChanged() }
    }
    static func completed() {
        if allow() { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.72) }
    }
    static func success() {
        if allow() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }
    static func warning() {
        if allow() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    }
    static func destructive() {
        if allow() { UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: 0.8) }
    }
}
