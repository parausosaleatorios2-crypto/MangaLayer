import SwiftUI

// MARK: - Buttons

/// Press-down scale + glow + haptic. Used by every important action.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.95
    var haptic: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(ML.snappy, value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed && haptic { Haptics.tap() }
            }
    }
}

struct PrimaryButton: View {
    let title: String
    var icon: String? = nil
    var busy: Bool = false
    var style: Kind = .accent
    let action: () -> Void

    enum Kind { case accent, signal, quiet, danger }

    @State private var glow = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().tint(.white).controlSize(.small)
                } else if let icon {
                    Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .accessibilityHidden(true)
                }
                Text(title).font(ML.Typo.headline)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(style == .quiet ? ML.Palette.text : .white)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(style == .quiet ? 0.12 : 0.18), lineWidth: 1))
            .shadow(color: shadowColor.opacity(glow ? 0.55 : 0.25), radius: glow ? 18 : 10, y: 6)
        }
        .buttonStyle(PressableStyle())
        .disabled(busy)
        .onAppear { withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { glow = style != .quiet } }
    }

    @ViewBuilder private var background: some View {
        switch style {
        case .accent: ML.accentGradient
        case .signal: ML.signalGradient
        case .quiet: ML.Palette.raised
        case .danger: ML.Palette.danger.opacity(0.85)
        }
    }

    private var shadowColor: Color {
        switch style {
        case .accent: return ML.Palette.accent
        case .signal: return ML.Palette.signal
        case .quiet: return .black
        case .danger: return ML.Palette.danger
        }
    }
}

struct IconButton: View {
    let icon: String
    var label: String = ""
    var a11y: String? = nil
    var active: Bool = false
    var tint: Color = ML.Palette.accent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .symbolEffect(.bounce, value: active)
                    .frame(width: 44, height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(active ? tint.opacity(0.22) : Color.white.opacity(0.04))
                    )
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(active ? tint.opacity(0.7) : ML.Palette.stroke, lineWidth: 1))
                    .foregroundStyle(active ? tint : ML.Palette.text)
                if !label.isEmpty {
                    Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(active ? tint : ML.Palette.textDim)
                        .lineLimit(1).fixedSize()
                }
            }
            .frame(minWidth: label.isEmpty ? nil : 58)
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .accessibilityLabel(a11y ?? (label.isEmpty ? icon : label))
    }
}

// MARK: - Chips, headers

struct Chip: View {
    let text: String
    var icon: String? = nil
    var selected: Bool = false
    var tint: Color = ML.Palette.accent
    var action: (() -> Void)? = nil

    var body: some View {
        let content = HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.system(size: 11, weight: .semibold)).accessibilityHidden(true) }
            Text(text).font(ML.Typo.caption)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Capsule().fill(selected ? tint.opacity(0.22) : Color.white.opacity(0.05)))
        .overlay(Capsule().strokeBorder(selected ? tint.opacity(0.8) : ML.Palette.stroke, lineWidth: 1))
        .foregroundStyle(selected ? tint : ML.Palette.textDim)

        if let action {
            Button(action: { withAnimation(ML.snappy) { action() } }) { content }.buttonStyle(PressableStyle(scale: 0.93))
        } else {
            content
        }
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(ML.Typo.headline)
            if let subtitle { Text(subtitle).font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Progress

struct AIProgressRing: View {
    var progress: Double
    var size: CGFloat = 120
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.07), lineWidth: 10)
            Circle()
                .trim(from: 0, to: max(0.02, progress))
                .stroke(ML.signalGradient, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(ML.spring, value: progress)
            Circle()
                .trim(from: 0, to: 0.12)
                .stroke(ML.Palette.signal.opacity(0.5), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(spin ? 360 : 0))
                .padding(-10)
                .animation(.linear(duration: 1.4).repeatForever(autoreverses: false), value: spin)
            Text("\(Int(progress * 100))%")
                .font(.system(size: size * 0.2, weight: .bold, design: .rounded))
                .contentTransition(.numericText())
                .animation(ML.snappy, value: progress)
        }
        .frame(width: size, height: size)
        .onAppear { spin = true }
    }
}

struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1
    func body(content: Content) -> some View {
        content.overlay(
            GeometryReader { geo in
                LinearGradient(colors: [.clear, .white.opacity(0.18), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: geo.size.width * 0.5)
                    .offset(x: phase * geo.size.width * 1.5)
            }
            .mask(content)
        )
        .onAppear { withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 } }
    }
}

extension View {
    func shimmer() -> some View { modifier(Shimmer()) }
}

// MARK: - Toast

struct ToastMessage: Identifiable, Equatable {
    enum Kind { case success, info, error }
    let id = UUID()
    let text: String
    var kind: Kind = .info
}

struct ToastView: View {
    let toast: ToastMessage
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).symbolEffect(.bounce, value: toast.id)
            Text(toast.text).font(ML.Typo.body).lineLimit(3)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.5), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
        .padding(.horizontal)
    }
    private var icon: String {
        switch toast.kind { case .success: "checkmark.circle.fill"; case .info: "sparkles"; case .error: "exclamationmark.triangle.fill" }
    }
    private var color: Color {
        switch toast.kind { case .success: ML.Palette.success; case .info: ML.Palette.signal; case .error: ML.Palette.danger }
    }
}

extension View {
    func toast(_ toast: Binding<ToastMessage?>) -> some View {
        overlay(alignment: .top) {
            if let t = toast.wrappedValue {
                ToastView(toast: t)
                    .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.9)))
                    .task(id: t.id) {
                        try? await Task.sleep(for: .seconds(2.6))
                        withAnimation(ML.spring) { if toast.wrappedValue?.id == t.id { toast.wrappedValue = nil } }
                    }
                    .padding(.top, 8)
            }
        }
        .animation(ML.spring, value: toast.wrappedValue)
    }
}

// MARK: - Confirmation sheet (animated)

struct ConfirmCard: View {
    let title: String
    let message: String
    var confirmTitle: String = "Confirmar"
    var destructive: Bool = false
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @State private var appear = false

    var body: some View {
        ZStack {
            Color.black.opacity(appear ? 0.55 : 0).ignoresSafeArea().onTapGesture { dismiss(onCancel) }
            VStack(spacing: 16) {
                Image(systemName: destructive ? "exclamationmark.triangle.fill" : "wand.and.stars")
                    .font(.system(size: 30)).foregroundStyle(destructive ? ML.Palette.warning : ML.Palette.signal)
                    .symbolEffect(.pulse)
                Text(title).font(ML.Typo.title).multilineTextAlignment(.center)
                Text(message).font(ML.Typo.body).foregroundStyle(ML.Palette.textDim).multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    PrimaryButton(title: "Cancelar", style: .quiet) { dismiss(onCancel) }
                    PrimaryButton(title: confirmTitle, style: destructive ? .danger : .accent) { dismiss(onConfirm) }
                }
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(ML.Palette.graphite)
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(ML.Palette.strokeStrong)))
            .padding(24)
            .scaleEffect(appear ? 1 : 0.85)
            .opacity(appear ? 1 : 0)
        }
        .onAppear { withAnimation(ML.spring) { appear = true }; Haptics.warning() }
    }

    private func dismiss(_ then: @escaping () -> Void) {
        withAnimation(ML.snappy) { appear = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { then() }
    }
}

// MARK: - Floating action menu

struct FloatingMenuItem: Identifiable {
    let id = UUID()
    let icon: String
    let title: String
    let action: () -> Void
}

struct FloatingActionMenu: View {
    let items: [FloatingMenuItem]
    @State private var open = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if open {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                    Button {
                        withAnimation(ML.spring) { open = false }
                        item.action()
                    } label: {
                        HStack(spacing: 10) {
                            Text(item.title).font(ML.Typo.caption)
                            Image(systemName: item.icon).frame(width: 22)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(ML.Palette.strokeStrong))
                    }
                    .buttonStyle(PressableStyle())
                    .transition(.scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity)
                        .animation(ML.spring.delay(Double(items.count - idx) * 0.03)))
                }
            }
            Button {
                Haptics.press()
                withAnimation(ML.spring) { open.toggle() }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .bold))
                    .rotationEffect(.degrees(open ? 45 : 0))
                    .frame(width: 58, height: 58)
                    .background(Circle().fill(ML.accentGradient))
                    .shadow(color: ML.Palette.accent.opacity(0.6), radius: open ? 22 : 12)
                    .foregroundStyle(.white)
            }
            .buttonStyle(PressableStyle(scale: 0.9, haptic: false))
        }
    }
}

// MARK: - Empty state

struct EmptyState: View {
    let icon: String
    let title: String
    let message: String
    @State private var float = false
    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(ML.Palette.accent.opacity(0.12)).frame(width: 110, height: 110).blur(radius: 8)
                Image(systemName: icon).font(.system(size: 44, weight: .light)).foregroundStyle(ML.signalGradient)
                    .offset(y: float ? -4 : 4)
            }
            Text(title).font(ML.Typo.title)
            Text(message).font(ML.Typo.body).foregroundStyle(ML.Palette.textDim).multilineTextAlignment(.center)
        }
        .padding(32)
        .onAppear { withAnimation(.easeInOut(duration: 2).repeatForever(autoreverses: true)) { float = true } }
    }
}

struct CheckerboardBackground: View {
    var square: CGFloat = 10
    var body: some View {
        Canvas { ctx, size in
            let cols = Int(ceil(size.width / square)), rows = Int(ceil(size.height / square))
            for r in 0..<rows {
                for c in 0..<cols where (r + c) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: CGFloat(c) * square, y: CGFloat(r) * square, width: square, height: square)),
                             with: .color(Color.white.opacity(0.06)))
                }
            }
        }
        .background(Color(white: 0.09))
    }
}
