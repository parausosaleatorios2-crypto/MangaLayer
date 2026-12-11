import SwiftUI

/// MangaLayer design system: graphite surfaces, one violet accent, one cyan signal colour.
enum ML {
    enum Palette {
        static let ink = Color(red: 0.035, green: 0.035, blue: 0.05)          // app background
        static let graphite = Color(red: 0.075, green: 0.075, blue: 0.10)     // panels
        static let raised = Color(red: 0.11, green: 0.11, blue: 0.145)        // cards
        static let stroke = Color.white.opacity(0.08)
        static let strokeStrong = Color.white.opacity(0.16)
        static let text = Color(white: 0.94)
        static let textDim = Color(white: 0.62)
        static let textFaint = Color(white: 0.42)
        static let accent = Color(red: 0.553, green: 0.478, blue: 0.996)      // violet
        static let signal = Color(red: 0.25, green: 0.78, blue: 0.88)         // cyan – AI / reconstruction
        static let success = Color(red: 0.35, green: 0.85, blue: 0.55)
        static let warning = Color(red: 1.0, green: 0.72, blue: 0.3)
        static let danger = Color(red: 1.0, green: 0.38, blue: 0.42)
    }

    enum Metric {
        static let radius: CGFloat = 18
        static let radiusSmall: CGFloat = 12
        static let pad: CGFloat = 16
        static let gap: CGFloat = 12
    }

    enum Typo {
        static let display = Font.system(size: 34, weight: .bold, design: .rounded)
        static let title = Font.system(size: 22, weight: .semibold, design: .rounded)
        static let headline = Font.system(size: 17, weight: .semibold, design: .rounded)
        static let body = Font.system(size: 15, weight: .regular)
        static let caption = Font.system(size: 12, weight: .medium)
        static let mono = Font.system(size: 12, weight: .medium, design: .monospaced)
    }

    static let accentGradient = LinearGradient(colors: [Palette.accent, Color(red: 0.42, green: 0.36, blue: 0.98)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
    static let signalGradient = LinearGradient(colors: [Palette.signal, Palette.accent],
                                               startPoint: .leading, endPoint: .trailing)
    static let backgroundGradient = LinearGradient(colors: [Palette.ink, Color(red: 0.06, green: 0.055, blue: 0.09)],
                                                   startPoint: .top, endPoint: .bottom)

    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.78)
    static let snappy = Animation.spring(response: 0.26, dampingFraction: 0.82)
}

extension View {
    func mlCard(padding: CGFloat = ML.Metric.pad) -> some View {
        self.padding(padding)
            .background(
                RoundedRectangle(cornerRadius: ML.Metric.radius, style: .continuous)
                    .fill(ML.Palette.raised)
                    .overlay(RoundedRectangle(cornerRadius: ML.Metric.radius, style: .continuous)
                        .strokeBorder(ML.Palette.stroke, lineWidth: 1))
            )
    }

    func mlScreen() -> some View {
        self.background(ML.backgroundGradient.ignoresSafeArea())
            .foregroundStyle(ML.Palette.text)
    }
}

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func press() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}
