import SwiftUI
import AppKit

// MARK: - Color helpers

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

// MARK: - Theme

enum BenchTheme {
    // Anchored directly to AppIcon's cool mist-silver & Nordic cobalt blue (#356D9F)
    static let accent = Color.adaptive(light: 0x2F6698, dark: 0x64A5E0)
    static let accentHover = Color.adaptive(light: 0x265682, dark: 0x7AB6EC)
    static let accentSoft = Color.adaptive(light: 0x2F6698, dark: 0x64A5E0).opacity(0.12)
    static let onAccent = Color.adaptive(light: 0xFFFFFF, dark: 0x0A1118)

    static let clipboard = Color.adaptive(light: 0x2F6698, dark: 0x64A5E0)
    static let capture = Color.adaptive(light: 0x2F6698, dark: 0x64A5E0)
    static let mouse = Color.adaptive(light: 0x2F6698, dark: 0x64A5E0)
    static let windowTiling = Color.adaptive(light: 0x2F6698, dark: 0x64A5E0)
    static let battery = Color.adaptive(light: 0x2F6698, dark: 0x64A5E0)
    static let storage = Color.adaptive(light: 0x2F6698, dark: 0x64A5E0)
    static let system = Color.adaptive(light: 0x4A678A, dark: 0x8BA9CC)

    static let success = Color.adaptive(light: 0x1F8A6E, dark: 0x4BC5A2)
    static let warning = Color.adaptive(light: 0xB87A2A, dark: 0xDFAA5C)
    static let danger = Color.adaptive(light: 0xC64444, dark: 0xEB7070)

    static let text = Color.adaptive(light: 0x131E2A, dark: 0xEBF1F7)
    static let secondary = Color.adaptive(light: 0x4C6075, dark: 0x95A8BC)
    static let tertiary = Color.adaptive(light: 0x7D90A3, dark: 0x677A8E)

    static let surface = Color.adaptive(light: 0xFFFFFF, dark: 0xFFFFFF).opacity(0.001)
    static let cardFill = Color.adaptive(light: 0xFFFFFF, dark: 0xFFFFFF)
    static let stroke = Color.adaptive(light: 0x172B40, dark: 0xD2E4F5).opacity(0.085)
    static let strokeStrong = Color.adaptive(light: 0x172B40, dark: 0xD2E4F5).opacity(0.16)
    static let rowHover = Color.adaptive(light: 0x2F6698, dark: 0x64A5E0).opacity(0.045)
    static let sidebarHover = Color.adaptive(light: 0x172B40, dark: 0xE2EFFC).opacity(0.055)
    static let controlTrack = Color.adaptive(light: 0x172B40, dark: 0xE2EFFC).opacity(0.075)

    static let pageLight = Color(hex: 0xF3F6F9)
    static let pageDark = Color(hex: 0x10141B)
    static let sidebarLight = Color(hex: 0xE8EEF4)
    static let sidebarDark = Color(hex: 0x151B23)
    static let panelLight = Color(hex: 0xFFFFFF)
    static let panelDark = Color(hex: 0x1B222D)

    static let uiFont = Font.system(size: 13, weight: .regular)
    static let mono = Font.system(size: 12, design: .monospaced)

    static func tint(for id: ModuleID) -> Color {
        switch id {
        case .clipboard: return clipboard
        case .capture: return capture
        case .mouse: return mouse
        case .windowTiling: return windowTiling
        case .battery: return battery
        case .storage: return storage
        }
    }
}

// MARK: - Background

struct BenchBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        (scheme == .dark ? BenchTheme.pageDark : BenchTheme.pageLight)
            .ignoresSafeArea()
    }
}

// MARK: - Surfaces

struct GlassPanel<Content: View>: View {
    var padding: CGFloat = 16
    var radius: CGFloat = 12
    var tint: Color? = nil
    var bordered: Bool = true
    @ViewBuilder var content: Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(scheme == .dark ? BenchTheme.panelDark : BenchTheme.panelLight)
                    .overlay {
                        if let tint {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(tint.opacity(scheme == .dark ? 0.065 : 0.035))
                        }
                    }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                if bordered {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            scheme == .dark ? Color(hex: 0xD2E4F5, opacity: 0.09) : Color(hex: 0x172B40, opacity: 0.085),
                            lineWidth: 1
                        )
                }
            }
    }
}

// MARK: - Glyphs

struct GlyphTile: View {
    let symbol: String
    var tint: Color = BenchTheme.accent
    var size: CGFloat = 32
    var radius: CGFloat = 9
    var active: Bool = true

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(active ? 0.16 : 0.08), tint.opacity(active ? 0.07 : 0.03)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(tint.opacity(active ? 0.22 : 0.10), lineWidth: 0.8)
            Image(systemName: symbol)
                .font(.system(size: size * 0.45, weight: .medium))
                .foregroundStyle(active ? tint : BenchTheme.tertiary)
        }
        .frame(width: size, height: size)
    }
}

struct StatusDot: View {
    var color: Color = BenchTheme.success
    var active: Bool = true
    var body: some View {
        Circle()
            .fill(active ? color : BenchTheme.tertiary)
            .frame(width: 6, height: 6)
            .overlay(Circle().stroke(color.opacity(0.22), lineWidth: active ? 3.5 : 0))
    }
}

struct InfoPill: View {
    let text: String
    var icon: String? = nil
    var tint: Color = BenchTheme.secondary

    var body: some View {
        HStack(spacing: 4.5) {
            if let icon {
                Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule().fill(tint.opacity(0.10))
        )
        .overlay(Capsule().strokeBorder(tint.opacity(0.18), lineWidth: 0.7))
        .fixedSize(horizontal: true, vertical: true)
    }
}

struct KeyCap: View {
    let text: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(BenchTheme.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6.5)
            .frame(minWidth: 22, minHeight: 20)
            .background(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.08) : BenchTheme.panelLight)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .strokeBorder(BenchTheme.strokeStrong, lineWidth: 0.8)
            )
            .fixedSize(horizontal: true, vertical: true)
    }
}

@MainActor
struct ShortcutBadgeLink: View {
    var label: String? = nil
    let text: String
    var tint: Color = BenchTheme.accent
    var action: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    private var badgeSurface: some View {
        HStack(spacing: 8) {
            if let label {
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(hovering ? BenchTheme.text : BenchTheme.secondary)
                    .lineLimit(1)
                Rectangle()
                    .fill(hovering ? tint.opacity(0.28) : BenchTheme.stroke)
                    .frame(width: 1, height: 12)
            }
            Text(text)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .tracking(1.0)
                .foregroundStyle(hovering ? tint : (label == nil ? BenchTheme.secondary : BenchTheme.text))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(minWidth: label == nil ? 52 : nil, minHeight: 28)
        .fixedSize(horizontal: true, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(scheme == .dark ? Color.white.opacity(0.05) : BenchTheme.pageLight)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hovering ? tint.opacity(scheme == .dark ? 0.12 : 0.065) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(hovering ? tint.opacity(0.50) : BenchTheme.stroke, lineWidth: 0.85)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    var body: some View {
        Group {
            if let action {
                Button(action: action) {
                    badgeSurface
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .help("修改快捷键")
            } else {
                badgeSurface
            }
        }
        .accessibilityLabel(label.map { "\($0)快捷键 \(text)" } ?? "快捷键 \(text)")
    }
}

// MARK: - Buttons

struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = BenchTheme.accent
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonBody(configuration: configuration, tint: tint, compact: compact)
    }

    private struct PrimaryButtonBody: View {
        let configuration: Configuration
        let tint: Color
        let compact: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                .foregroundStyle(BenchTheme.onAccent)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, compact ? 12 : 16)
                .padding(.vertical, compact ? 5 : 8.5)
                .frame(minHeight: compact ? 28 : nil)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(configuration.isPressed ? 0.82 : (hovering ? 0.92 : 1.0)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(hovering ? 0.24 : 0.14), lineWidth: 0.7)
                )
                .scaleEffect(configuration.isPressed ? 0.985 : 1)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
        }
    }
}

struct GhostButtonStyle: ButtonStyle {
    var tint: Color = BenchTheme.secondary
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        GhostButtonBody(configuration: configuration, tint: tint, compact: compact)
    }

    private struct GhostButtonBody: View {
        let configuration: Configuration
        let tint: Color
        let compact: Bool
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, compact ? 10 : 13)
                .padding(.vertical, compact ? 5 : 7.5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            configuration.isPressed
                            ? tint.opacity(0.14)
                            : (hovering ? tint.opacity(0.08) : (scheme == .dark ? Color.white.opacity(0.05) : BenchTheme.pageLight))
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(hovering ? BenchTheme.strokeStrong : BenchTheme.stroke, lineWidth: 0.8)
                )
                .scaleEffect(configuration.isPressed ? 0.985 : 1)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
        }
    }
}

struct IconButtonStyle: ButtonStyle {
    var tint: Color = BenchTheme.secondary
    var size: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, tint: tint, size: size)
    }

    private struct IconButtonBody: View {
        let configuration: Configuration
        let tint: Color
        let size: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            configuration.isPressed
                            ? BenchTheme.text.opacity(0.12)
                            : (hovering ? BenchTheme.text.opacity(0.08) : BenchTheme.controlTrack)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(hovering ? BenchTheme.strokeStrong : BenchTheme.stroke, lineWidth: 0.7)
                )
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

// MARK: - Layout helpers

struct EmptyHint: View {
    let icon: String
    let title: String
    var detail: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(BenchTheme.tertiary)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(BenchTheme.secondary)
            if let detail {
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BenchTheme.tertiary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
    }
}

struct SettingsSectionHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    let icon: String
    var tint: Color = BenchTheme.accent
    @ViewBuilder var trailing: Trailing

    init(
        title: String,
        subtitle: String,
        icon: String,
        tint: Color = BenchTheme.accent,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.tint = tint
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 13) {
            GlyphTile(symbol: icon, tint: tint, size: 34, radius: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 21, weight: .semibold))
                    .tracking(-0.35)
                    .foregroundStyle(BenchTheme.text)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(BenchTheme.secondary)
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    var trailing: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(BenchTheme.secondary)
                    Spacer()
                    if let trailing {
                        Text(trailing)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(BenchTheme.tertiary)
                    }
                }
                .padding(.horizontal, 4)
            }
            GlassPanel(padding: 0, radius: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    content
                }
            }
        }
    }
}

struct SettingsRow<Badge: View, Control: View>: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var tint: Color = BenchTheme.accent
    @ViewBuilder var badge: Badge
    @ViewBuilder var control: Control

    @State private var hovering = false

    init(
        title: String,
        subtitle: String? = nil,
        icon: String? = nil,
        tint: Color = BenchTheme.accent,
        @ViewBuilder badge: () -> Badge,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.tint = tint
        self.badge = badge()
        self.control = control()
    }

    init(
        title: String,
        subtitle: String? = nil,
        icon: String? = nil,
        tint: Color = BenchTheme.accent,
        @ViewBuilder control: () -> Control
    ) where Badge == EmptyView {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.tint = tint
        self.badge = EmptyView()
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 22, alignment: .center)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 8) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(BenchTheme.text)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: true)
                    badge
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            control
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .background(hovering ? BenchTheme.rowHover : Color.clear)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
    }
}

struct SettingsDivider: View {
    var inset: CGFloat = 16
    var body: some View {
        Rectangle()
            .fill(BenchTheme.stroke)
            .frame(height: 1)
            .padding(.leading, inset)
    }
}

// MARK: - Machined Interactive Controls

struct BenchSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var accessibilityLabel: String
    var tint: Color = BenchTheme.accent

    @Namespace private var thumbNS
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredID: Option.ID?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let selected = selection == option
                let hovered = hoveredID == option.id
                Button {
                    if selection != option {
                        if reduceMotion {
                            selection = option
                        } else {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                                selection = option
                            }
                        }
                    }
                } label: {
                    Text(title(option))
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? tint : (hovered ? BenchTheme.text : BenchTheme.secondary))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: true)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .padding(.horizontal, 8)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(scheme == .dark ? Color(hex: 0x283344) : Color.white)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(
                                                scheme == .dark ? Color.white.opacity(0.12) : BenchTheme.strokeStrong,
                                                lineWidth: 0.7
                                            )
                                    )
                                    .matchedGeometryEffect(id: "thumb", in: thumbNS)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredID = hovering ? option.id : (hoveredID == option.id ? nil : hoveredID)
                }
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(BenchTheme.controlTrack)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(BenchTheme.stroke, lineWidth: 0.8)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct BenchPrecisionSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let valueText: String
    var defaultValue: Double? = nil
    var tint: Color = BenchTheme.accent
    var accessibilityLabel: String

    @State private var hoveringTrack = false
    @State private var isDragging = false

    private var span: Double { max(0.0001, range.upperBound - range.lowerBound) }
    private var fraction: Double {
        min(max((value - range.lowerBound) / span, 0), 1)
    }

    var body: some View {
        HStack(spacing: 10) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let thumbRadius: CGFloat = (hoveringTrack || isDragging) ? 7.75 : 7
                let usable = max(1, width - 14)
                let thumbCenterX = 7 + usable * CGFloat(fraction)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(BenchTheme.controlTrack)
                        .frame(height: 4)
                    Capsule()
                        .fill(tint)
                        .frame(width: max(4, thumbCenterX), height: 4)
                    Circle()
                        .fill(Color.white)
                        .overlay(
                            Circle()
                                .strokeBorder(tint, lineWidth: 1.75)
                        )
                        .frame(width: thumbRadius * 2, height: thumbRadius * 2)
                        .position(x: thumbCenterX, y: geo.size.height / 2)
                        .animation(.easeOut(duration: 0.12), value: hoveringTrack || isDragging)
                }
                .frame(height: 22)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            isDragging = true
                            let clampedX = min(max(drag.location.x - 7, 0), usable)
                            let ratio = Double(clampedX / usable)
                            value = min(max(range.lowerBound + ratio * span, range.lowerBound), range.upperBound)
                        }
                        .onEnded { _ in
                            isDragging = false
                        }
                )
            }
            .frame(width: 156, height: 22)
            .onHover { hoveringTrack = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(valueText)
            .accessibilityAdjustableAction { direction in
                let step = span / 20
                switch direction {
                case .increment: value = min(range.upperBound, value + step)
                case .decrement: value = max(range.lowerBound, value - step)
                @unknown default: break
                }
            }

            Text(verbatim: valueText)
                .font(.system(size: 11.5, weight: isDragging ? .semibold : .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(isDragging ? tint : BenchTheme.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .frame(minWidth: 54, alignment: .trailing)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isDragging ? tint.opacity(0.12) : BenchTheme.controlTrack)
                )
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    if let defaultValue {
                        value = min(max(defaultValue, range.lowerBound), range.upperBound)
                    }
                }
                .help(defaultValue == nil ? valueText : "双击恢复默认值")
                .accessibilityHidden(true)
        }
    }
}

@MainActor
final class BenchDropdownMenuHandler: NSObject {
    private let onPick: (Int) -> Void

    init(onPick: @escaping (Int) -> Void) {
        self.onPick = onPick
    }

    @objc func pick(_ sender: NSMenuItem) {
        onPick(sender.tag)
    }
}

@MainActor
enum BenchDropdownMenuBuilder {
    static func makeMenu<Option: Hashable>(
        options: [Option],
        selected: Option,
        title: (Option) -> String,
        minimumWidth: CGFloat,
        onPick: @escaping (Int) -> Void
    ) -> (menu: NSMenu, handler: BenchDropdownMenuHandler) {
        let handler = BenchDropdownMenuHandler(onPick: onPick)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        menu.minimumWidth = max(minimumWidth, 132)

        for (index, option) in options.enumerated() {
            let item = NSMenuItem(
                title: title(option),
                action: #selector(BenchDropdownMenuHandler.pick(_:)),
                keyEquivalent: ""
            )
            item.target = handler
            item.tag = index
            item.state = (option == selected) ? .on : .off
            menu.addItem(item)
        }

        return (menu, handler)
    }
}

@MainActor
private final class BenchDropdownAnchorBox {
    weak var view: BenchDropdownMenuView?
}

@MainActor
private final class BenchDropdownMenuView: NSView {
    override var isFlipped: Bool { true }
    private var activeHandler: BenchDropdownMenuHandler?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    var isMouseCurrentlyInside: Bool {
        guard let window else { return false }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(point)
    }

    func popUpMenu<Option: Hashable>(
        options: [Option],
        selected: Option,
        title: (Option) -> String,
        onDismiss: () -> Void,
        onSelect: @escaping (Option) -> Void
    ) {
        var didFinishPopUp = false
        var deferredIndex: Int?
        let built = BenchDropdownMenuBuilder.makeMenu(
            options: options,
            selected: selected,
            title: title,
            minimumWidth: bounds.width
        ) { [weak self] index in
            if !didFinishPopUp {
                deferredIndex = index
            } else if options.indices.contains(index) {
                self?.activeHandler = nil
                onSelect(options[index])
            }
        }
        activeHandler = built.handler

        let picked = built.menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: bounds.height + 4),
            in: self
        )
        didFinishPopUp = true
        onDismiss()

        if let index = deferredIndex, options.indices.contains(index) {
            activeHandler = nil
            onSelect(options[index])
        } else if !picked {
            activeHandler = nil
        }
    }
}

private struct BenchDropdownAnchor: NSViewRepresentable {
    let box: BenchDropdownAnchorBox

    func makeNSView(context: Context) -> BenchDropdownMenuView {
        let view = BenchDropdownMenuView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: BenchDropdownMenuView, context: Context) {
        box.view = nsView
    }
}

/// Custom dropdown trigger matching Bench's machined control surfaces without native Aqua blue chrome.
@MainActor
struct BenchMenuPicker<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var accessibilityLabel: String
    var tint: Color = BenchTheme.accent
    var width: CGFloat? = nil
    var minWidth: CGFloat? = nil
    var isMuted: Bool = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    @State private var isOpen = false
    @State private var anchorBox = BenchDropdownAnchorBox()

    private var labelColor: Color {
        if isOpen { return tint }
        if hovering { return BenchTheme.text }
        return isMuted ? BenchTheme.secondary : BenchTheme.text
    }

    private var chevronColor: Color {
        if isOpen { return tint }
        return hovering ? BenchTheme.secondary : BenchTheme.tertiary
    }

    private var baseFill: Color {
        if isOpen {
            return scheme == .dark ? Color.white.opacity(0.06) : BenchTheme.panelLight
        }
        return scheme == .dark ? Color.white.opacity(0.05) : BenchTheme.pageLight
    }

    private var tintOverlay: Color {
        if isOpen {
            return tint.opacity(scheme == .dark ? 0.15 : 0.085)
        }
        if hovering {
            return tint.opacity(scheme == .dark ? 0.10 : 0.055)
        }
        return .clear
    }

    private var borderColor: Color {
        if isOpen { return tint.opacity(0.55) }
        return hovering ? BenchTheme.strokeStrong : BenchTheme.stroke
    }

    var body: some View {
        Button(action: openMenu) {
            HStack(spacing: 6) {
                Text(title(selection))
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: width == nil ? 8 : 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(chevronColor)
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(
                minWidth: width ?? (minWidth ?? 116),
                idealWidth: width,
                maxWidth: width,
                minHeight: 28,
                alignment: .leading
            )
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(baseFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(tintOverlay)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isOpen ? 1.0 : 0.85)
            )
            .background(BenchDropdownAnchor(box: anchorBox))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = isEnabled && $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: isOpen)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(title(selection))
        .accessibilityHint("打开选项菜单")
    }

    private func openMenu() {
        guard isEnabled, !isOpen, !options.isEmpty else { return }
        isOpen = true
        // Defer modal menu tracking one tick so SwiftUI paints the active border first.
        DispatchQueue.main.async {
            guard let anchorView = anchorBox.view, anchorView.window != nil else {
                isOpen = false
                return
            }
            anchorView.popUpMenu(
                options: options,
                selected: selection,
                title: title,
                onDismiss: {
                    isOpen = false
                    hovering = isEnabled && anchorView.isMouseCurrentlyInside
                },
                onSelect: { chosen in
                    if selection != chosen {
                        selection = chosen
                    }
                }
            )
        }
    }
}

/// Tactile multi-select chip replacing bare native checkboxes across Bench settings.
@MainActor
struct BenchToggleChip: View {
    let title: String
    @Binding var isOn: Bool
    var tint: Color = BenchTheme.accent

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button {
            guard isEnabled else { return }
            isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isOn ? tint : (scheme == .dark ? Color.white.opacity(0.06) : BenchTheme.panelLight))
                        .frame(width: 13, height: 13)
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(BenchTheme.onAccent)
                    } else {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(hovering ? tint.opacity(0.55) : BenchTheme.strokeStrong, lineWidth: 1.0)
                            .frame(width: 13, height: 13)
                    }
                }
                Text(title)
                    .font(.system(size: 11.5, weight: isOn ? .semibold : .medium))
                    .foregroundStyle(isOn ? tint : (hovering ? BenchTheme.text : BenchTheme.secondary))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .fixedSize(horizontal: true, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isOn ? (scheme == .dark ? Color.white.opacity(0.05) : BenchTheme.panelLight) : (scheme == .dark ? Color.white.opacity(0.05) : BenchTheme.pageLight))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isOn ? tint.opacity(scheme == .dark ? 0.16 : 0.10) : (hovering ? tint.opacity(scheme == .dark ? 0.10 : 0.055) : Color.clear))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isOn ? tint.opacity(0.48) : (hovering ? BenchTheme.strokeStrong : BenchTheme.stroke), lineWidth: isOn ? 0.95 : 0.85)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = isEnabled && $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.14), value: isOn)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : [.isButton])
    }
}

// MARK: - Visual effect

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = state
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
        view.state = state
    }
}

// MARK: - Toast

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
    var icon: String = "checkmark.circle.fill"
    var tint: Color = BenchTheme.accent
}

struct ToastStack: View {
    let toasts: [ToastMessage]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(toasts) { toast in
                HStack(spacing: 8) {
                    Image(systemName: toast.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(toast.tint)
                    Text(toast.text)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(BenchTheme.text)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    Capsule().fill(.regularMaterial)
                )
                .overlay(Capsule().strokeBorder(BenchTheme.stroke, lineWidth: 0.8))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: toasts)
        .allowsHitTesting(false)
    }
}

extension View {
    @ViewBuilder
    func benchOnChange<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(macOS 14.0, *) {
            self.onChange(of: value) { _, newValue in action(newValue) }
        } else {
            self.onChange(of: value, perform: action)
        }
    }

    @ViewBuilder
    func benchWindowDraggable() -> some View {
        if #available(macOS 15.0, *) {
            self.gesture(WindowDragGesture())
        } else {
            self.gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { _ in
                        if let event = NSApp.currentEvent, let window = event.window {
                            window.performDrag(with: event)
                        }
                    }
            )
        }
    }
}
