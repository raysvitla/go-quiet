import SwiftUI
import CoreText

// Colours, type and motion follow the web demos (index.html, desktop.html), which follow shf.club.
extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

enum T {
    static let paper = Color(hex: 0xfbf6ea), paper2 = Color(hex: 0xf3ecdb), ink = Color(hex: 0x141210)
    static let inkSoft = Color(hex: 0x141210).opacity(0.58)
    static let pink = Color(hex: 0xffa7f0), lime = Color(hex: 0xd9f27a)
    static let see = Color(hex: 0x1d4ed8), hear = Color(hex: 0xf5c518), feel = Color(hex: 0xe0452b)

    static func spring(_ d: Double) -> Animation { .timingCurve(0.34, 1.45, 0.5, 1, duration: d) }
    static func out(_ d: Double) -> Animation { .timingCurve(0.16, 1, 0.3, 1, duration: d) }
    static func ease(_ d: Double) -> Animation { .timingCurve(0.65, 0, 0.35, 1, duration: d) }
}

enum Fonts {
    static func register() {
        let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts")
        for name in ["BricolageGrotesque.ttf", "InstrumentSerif-Italic.ttf"] {
            if let url = dir?.appendingPathComponent(name) {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
}

extension Font {
    /// Helvetica Neue at its heaviest, as the demos' headline face.
    static func heavy(_ size: CGFloat) -> Font { .custom("HelveticaNeue-Bold", fixedSize: size) }
    static func serif(_ size: CGFloat) -> Font { .custom("InstrumentSerif-Italic", fixedSize: size) }
    /// Bricolage Grotesque is a variable font: weight 200–800, width 75–100.
    static func sans(_ size: CGFloat, weight: CGFloat = 600, width: CGFloat = 100) -> Font {
        let variation: [NSNumber: NSNumber] = [
            0x7767_6874: weight as NSNumber,                       // wght
            0x7764_7468: width as NSNumber,                        // wdth
            0x6F70_737A: min(96, max(12, size)) as NSNumber,       // opsz
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: "Bricolage Grotesque",
            kCTFontVariationAttribute: variation,
        ] as CFDictionary)
        return Font(CTFontCreateWithFontDescriptor(descriptor, size, nil))
    }
}

/// The hard offset shadow of the demos: an ink outline of the same shape, shifted down-right.
struct Sticker<S: InsettableShape>: ViewModifier {
    let shape: S
    var fill: Color
    var line: Color = T.ink
    var gap: Color = T.paper
    var lineWidth: CGFloat = 2
    var offset: CGFloat = 4
    var pressed = false

    func body(content: Content) -> some View {
        let lift = pressed ? offset * 0.75 : 0
        content
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(line, lineWidth: lineWidth))
            .offset(x: lift, y: lift)
            .background(
                shape.fill(line).overlay(shape.inset(by: lineWidth).fill(gap)).offset(x: offset, y: offset)
            )
    }
}

struct PillStyle: ButtonStyle {
    var fill: Color = T.paper
    var hoverFill: Color = T.pink
    var line: Color = T.ink
    var gap: Color = T.paper
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.sans(15, weight: 700, width: 85))
            .foregroundStyle(T.ink)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .modifier(Sticker(shape: Capsule(), fill: hover ? hoverFill : fill, line: line, gap: gap, pressed: configuration.isPressed))
            .animation(configuration.isPressed ? .easeOut(duration: 0.1) : T.spring(0.4), value: configuration.isPressed)
            .onHover { hover = $0 }
            .pointerStyle(.link)
    }
}

struct QuietLinkStyle: ButtonStyle {
    var color: Color
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.serif(19))
            .foregroundStyle(color.opacity(hover ? 0.95 : 0.5))
            .onHover { hover = $0 }
            .pointerStyle(.link)
            .contentShape(Rectangle())
    }
}

/// The one big button.
struct BigButton: View {
    var title: String
    var sub: String
    var size: CGFloat = 320
    var onDark = false
    var action: () -> Void
    @State private var pressed = false

    var body: some View {
        let line = onDark ? T.paper : T.ink, gap = onDark ? T.ink : T.paper
        let drop = size * 0.038, border = max(3, size * 0.0125)
        ZStack {
            Circle().fill(line).overlay(Circle().inset(by: border).fill(gap)).offset(x: drop, y: drop)
            Circle().fill(T.pink)
                .overlay(Circle().strokeBorder(line, lineWidth: border))
                .overlay(
                    VStack(spacing: size * 0.035) {
                        Text(title.uppercased()).font(.heavy(size * 0.165)).tracking(-size * 0.005)
                        Text(sub).font(.serif(size * 0.068)).opacity(0.85)
                    }
                    .foregroundStyle(T.ink)
                )
                .offset(x: pressed ? drop * 0.75 : 0, y: pressed ? drop * 0.75 : 0)
                .scaleEffect(pressed ? 0.97 : 1)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .pointerStyle(.link)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !pressed { withAnimation(.easeOut(duration: 0.12)) { pressed = true } } }
                .onEnded { _ in
                    withAnimation(T.spring(0.55)) { pressed = false }
                    action()
                }
        )
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

struct Logo: View {
    var color: Color = T.ink
    var body: some View {
        Circle().strokeBorder(color, lineWidth: 2).frame(width: 14, height: 14)
            .overlay(Circle().fill(color).frame(width: 4, height: 4))
    }
}
