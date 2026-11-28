import SwiftUI

/// What a theme looks like. Add a theme: add a case to AppTheme (Core/Models)
/// and its style here.
struct ThemeStyle {
    var background: AnyView
    var accent: Color
    var secondAccent: Color
    var text: Color
    var card: Color
    var titleFont: Font
    /// SF Symbol shown above the page title.
    var symbol: String
}

extension AppTheme {
    var style: ThemeStyle {
        switch self {
        case .christmas:
            return ThemeStyle(
                background: AnyView(ChristmasBackground()),
                accent: Color(red: 0.80, green: 0.13, blue: 0.16),
                secondAccent: Color(red: 0.96, green: 0.78, blue: 0.35),
                text: .white,
                card: Color.white.opacity(0.12),
                titleFont: .system(size: 34, weight: .bold, design: .serif),
                symbol: "gift.fill")
        }
    }
}

/// Night sky over a pine-green glow, with snow falling.
struct ChristmasBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.04, green: 0.07, blue: 0.18),
                                    Color(red: 0.05, green: 0.20, blue: 0.16)],
                           startPoint: .top, endPoint: .bottom)
            Snowfall(still: reduceMotion)
        }
        .ignoresSafeArea()
    }
}

struct Snowfall: View {
    var still = false
    private let flakes: [(x: Double, speed: Double, size: Double, sway: Double, phase: Double)] = {
        var g = SeededRandom(seed: 12_25)
        return (0..<70).map { _ in
            (g.next(), 0.03 + g.next() * 0.06, 1.5 + g.next() * 3, 0.01 + g.next() * 0.03, g.next() * 6.28)
        }
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                for f in flakes {
                    let y = (f.phase / 6.28 + t * f.speed).truncatingRemainder(dividingBy: 1)
                    let x = f.x + sin(t * 0.6 + f.phase) * f.sway
                    let rect = CGRect(x: x * size.width, y: y * (size.height + 20) - 10,
                                      width: f.size, height: f.size)
                    ctx.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.35 + f.size / 10)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Fixed flake positions, so the snow looks the same every launch.
struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }
}

/// A frosted card on the theme background.
struct Card<Content: View>: View {
    let theme: AppTheme
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(theme.style.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.15)))
    }
}

struct ThemedButtonStyle: ButtonStyle {
    var color: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(color.opacity(configuration.isPressed ? 0.7 : 1),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
