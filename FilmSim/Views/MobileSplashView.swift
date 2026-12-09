import SwiftUI
import CoreText

/// The cold-launch curtain. The darkroom light comes up, the wordmark and the
/// site's slogan are exposed, and the library takes over after two seconds.
///
/// The static launch screen (`UILaunchScreen` in Info.plist) is the same night
/// colour, so the handoff has no white flash before this view appears.
struct MobileSplashView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    var body: some View {
        ZStack {
            MobileSplashPalette.night.ignoresSafeArea()
            MobileSplashBackdrop().ignoresSafeArea()
            MobileSplashFilmEdges().ignoresSafeArea()
            GeometryReader { proxy in
                let compact = proxy.size.height < 620
                let wide = proxy.size.width >= 640 && proxy.size.height >= 620
                content(compact: compact, wide: wide)
                    .frame(maxWidth: wide ? 760 : 560)
                    .padding(.horizontal, compact ? 30 : (wide ? 56 : 36))
                    // The whole group is centred on the upper golden-ratio
                    // line (0.382 of the full screen height).
                    .position(x: proxy.size.width / 2, y: proxy.size.height * 0.382)
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("FilmSim，把照片，冲成胶片")
        .accessibilityIdentifier("splash-screen")
        .task {
            guard !revealed else { return }
            // One frame of night first, then the safelight rises.
            try? await Task.sleep(for: .milliseconds(60))
            revealed = true
        }
    }

    private func content(compact: Bool, wide: Bool) -> some View {
        VStack(spacing: 0) {
            Text("胶片模拟相机")
                .font(.system(size: wide ? 10.5 : 9, weight: .medium, design: .monospaced))
                .tracking(wide ? 3.2 : 2.6)
                .foregroundStyle(MobileSplashPalette.gold.opacity(0.78))
                .opacity(revealed ? 1 : 0)
                .offset(y: revealOffset)
                .animation(revealAnimation(delay: 0.12), value: revealed)

            Text("FilmSim")
                .font(.custom("SnellRoundhand", size: wide ? 88 : (compact ? 46 : 62)))
                .foregroundStyle(MobileSplashPalette.paper)
                .padding(.top, wide ? 20 : (compact ? 8 : 14))
                .opacity(revealed ? 1 : 0)
                .offset(y: revealOffset)
                .scaleEffect(revealed ? 1 : 0.985)
                .animation(revealAnimation(delay: 0.18), value: revealed)

            HStack(spacing: 9) {
                Capsule()
                    .fill(MobileSplashPalette.gold.opacity(0.5))
                    .frame(width: wide ? 56 : (compact ? 32 : 40), height: 0.75)
                Rectangle()
                    .fill(MobileSplashPalette.gold.opacity(0.85))
                    .frame(width: 3, height: 3)
                    .rotationEffect(.degrees(45))
                Capsule()
                    .fill(MobileSplashPalette.gold.opacity(0.5))
                    .frame(width: wide ? 56 : (compact ? 32 : 40), height: 0.75)
            }
            .padding(.top, wide ? 18 : (compact ? 11 : 14))
            .scaleEffect(x: revealed ? 1 : 0.18, y: 1, anchor: .center)
            .opacity(revealed ? 1 : 0)
            .animation(revealAnimation(delay: 0.34), value: revealed)

            Text("把照片，冲成胶片")
                .font(MobileSplashSerif.font(size: wide ? 31 : (compact ? 18 : 23)))
                .tracking(wide ? -0.45 : (compact ? -0.25 : -0.35))
                .foregroundStyle(MobileSplashPalette.paper.opacity(0.92))
                .padding(.top, wide ? 26 : (compact ? 14 : 19))
                .opacity(revealed ? 1 : 0)
                .offset(y: revealOffset)
                .animation(revealAnimation(delay: 0.42), value: revealed)

            Text("拍摄 · 冲印 · 印相 · 装裱")
                .font(.system(size: wide ? 10.5 : 9, weight: .regular, design: .monospaced))
                .tracking(wide ? 3.2 : 2.4)
                .foregroundStyle(MobileSplashPalette.paper.opacity(0.34))
                .padding(.top, wide ? 16 : (compact ? 10 : 13))
                .opacity(revealed ? 1 : 0)
                .animation(revealAnimation(delay: 0.56), value: revealed)
        }
    }

    private var revealOffset: CGFloat {
        revealed || reduceMotion ? 0 : 8
    }

    private func revealAnimation(delay: Double) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.72).delay(delay)
    }
}

enum MobileLaunchExperience {
    /// UITest hosts tap the library as soon as it exists, so an overlay that
    /// covers it would swallow those taps. A normal Debug launch still shows
    /// the splash; `--filmsim-show-splash` overrides the test skip.
    static var skipsSplash: Bool {
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--filmsim-show-splash") { return false }
        if process.arguments.contains("--filmsim-skip-splash") { return true }
        if process.environment["FILMSIM_SKIP_SPLASH"] == "1" { return true }
        #if DEBUG
        if process.environment["XCTestConfigurationFilePath"] != nil { return true }
        #endif
        return false
    }
}

/// The website sets this line in Noto Serif SC at weight 500. The app ships
/// the full variable face as a frame-font fallback; register it only for the
/// splash so the launch does not pay for every frame font.
private enum MobileSplashSerif {
    private static let register: Void = {
        guard let url = Bundle.main.url(forResource: "NotoSerifSC-Variable", withExtension: "ttf") else { return }
        var error: Unmanaged<CFError>?
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
    }()

    static func font(size: CGFloat) -> Font {
        _ = register
        return .custom("NotoSerifSC-Medium", size: size)
    }
}

enum MobileSplashPalette {
    static let night = Color(red: 0.051, green: 0.051, blue: 0.047)
    static let paper = Color(red: 0.957, green: 0.925, blue: 0.878)
    static let gold = Color(red: 0.847, green: 0.694, blue: 0.463)
    static let seal = Color(red: 0.671, green: 0.220, blue: 0.165)
}

private struct MobileSplashBackdrop: View {
    var body: some View {
        GeometryReader { proxy in
            let extent = max(proxy.size.width, proxy.size.height)
            ZStack {
                MobileSplashPalette.night
                RadialGradient(
                    colors: [
                        MobileSplashPalette.gold.opacity(0.24),
                        MobileSplashPalette.gold.opacity(0.055),
                        .clear,
                    ],
                    center: UnitPoint(x: 0.5, y: 0.38),
                    startRadius: 0,
                    endRadius: extent * 0.40
                )
                RadialGradient(
                    colors: [MobileSplashPalette.seal.opacity(0.11), .clear],
                    center: UnitPoint(x: 0.5, y: 0.12),
                    startRadius: 0,
                    endRadius: extent * 0.30
                )
                RadialGradient(
                    colors: [.clear, .clear, Color.black.opacity(0.72)],
                    center: .center,
                    startRadius: extent * 0.10,
                    endRadius: extent * 0.60
                )
                MobileSplashGrain()
            }
        }
        .allowsHitTesting(false)
    }
}

/// A stable film grain, not a per-launch random field, so the design does not
/// shimmer between launches.
private struct MobileSplashGrain: View {
    var body: some View {
        Canvas { context, size in
            var random = MobileSplashRandom(seed: 0x4649_4C4D_5349_4D)
            let count = min(1400, max(420, Int(size.width * size.height / 1700)))
            for _ in 0..<count {
                let x = Double.random(in: 0..<size.width, using: &random)
                let y = Double.random(in: 0..<size.height, using: &random)
                let diameter = Double.random(in: 0.5...1.4, using: &random)
                let opacity = Double.random(in: 0.012...0.05, using: &random)
                context.fill(
                    Path(ellipseIn: CGRect(x: x, y: y, width: diameter, height: diameter)),
                    with: .color(MobileSplashPalette.paper.opacity(opacity))
                )
            }
        }
        .allowsHitTesting(false)
    }
}

private struct MobileSplashFilmEdges: View {
    var body: some View {
        GeometryReader { proxy in
            let count = Int(proxy.size.height / 25) + 2
            HStack(spacing: 0) {
                edge(count: count)
                Spacer(minLength: 0)
                edge(count: count)
            }
        }
        .allowsHitTesting(false)
    }

    private func edge(count: Int) -> some View {
        VStack(spacing: 15) {
            ForEach(0..<count, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(MobileSplashPalette.paper.opacity(0.042))
                    .frame(width: 8, height: 10)
            }
        }
        .frame(width: 27)
        .offset(y: -20)
    }
}

private struct MobileSplashRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
