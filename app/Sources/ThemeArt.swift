import CoreText
import SwiftUI

// lockin's themes: what each one looks like (ring, numbers, windows, block screen, finish). Pure SwiftUI, no app
// state, because build.sh compiles this file into the Live Activity widget too, so the system island draws the same
// ring and numbers as lockin's own. Every ring is drawn on a 100×100 grid and scaled, like the theme review page.

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// A theme's typeface for numbers or headings.
enum ThemeFace: Hashable {
    case system(Font.Weight, Font.Design, wide: Bool = false)
    /// A font by PostScript name, with a lighter cut for small, quiet text.
    case named(String, lighter: String)
    /// SF Compact, which macOS doesn't hand out by name: read straight from its file.
    case compact(Font.Weight)

    /// `weight` nil: the theme's own weight. Otherwise the theme's family at about that weight.
    func font(_ size: CGFloat, _ weight: Font.Weight? = nil) -> Font {
        switch self {
        case let .system(w, design, wide):
            let f = Font.system(size: size, weight: weight ?? w, design: design)
            return wide ? f.width(.expanded) : f
        case let .named(name, lighter):
            let heavy = weight.map { $0 == .semibold || $0 == .bold || $0 == .heavy || $0 == .black } ?? true
            return Font.custom(heavy ? name : lighter, fixedSize: size)
        case let .compact(w):
            return CompactFont.font(size, weight ?? w)
        }
    }
}

private enum CompactFont {
    static let descriptors: [CTFontDescriptor] =
        (CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: "/System/Library/Fonts/SFCompact.ttf") as CFURL) as? [CTFontDescriptor]) ?? []
    static func font(_ size: CGFloat, _ w: Font.Weight) -> Font {
        let cut = w == .black ? "Black" : w == .heavy ? "Heavy" : w == .bold ? "Bold" : w == .semibold ? "Semibold"
            : w == .medium ? "Medium" : w == .light ? "Light" : w == .thin ? "Thin" : "Regular"
        if let d = descriptors.first(where: { (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String) == ".SFCompact-" + cut }) {
            return Font(CTFontCreateWithFontDescriptor(d, size, nil))
        }
        return .system(size: size, weight: w)
    }
}

struct ThemeLook: Identifiable, Hashable {
    let id: String
    let name: String
    let level: Int
    var accent: Color
    /// Bars and primary buttons: one color, or a gradient.
    var fills: [Color]
    /// Text on a primary (accent) button.
    var onAccent: Color = .black.opacity(0.88)
    /// Paper and poster themes: light windows (the island stays black).
    var light = false
    /// The window: its background (top to bottom), the sidebar, and the text color (nil: the system's).
    var windowTop: Color? = nil
    var windowBottom: Color? = nil
    var sidebar: Color? = nil
    var ink: Color? = nil
    /// The tint an opened island card fades into (nil: stays black).
    var wash: Color? = nil
    var numberFace: ThemeFace = .system(.semibold, .rounded)
    var headFace: ThemeFace = .system(.bold, .default)
    var upperHeads = false
    /// Under the task while it runs, and when it ends.
    var status = "Locked in"
    var done = "Done, nice work"
    /// The block screen's headline. {thing} is the site or app, {end} when the session ends.
    var coverHead = "{thing} can wait"
    /// A system sound for the finish, when theme sounds are on.
    var sound: String? = nil
    /// The island's time at this size: wide and condensed faces need a nudge to sit like the rest.
    var timeScale: CGFloat = 1
    /// Classic's color (green, ocean, sunset, violet).
    var tint = "green"

    static func == (a: ThemeLook, b: ThemeLook) -> Bool { a.id == b.id && a.tint == b.tint }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(tint) }

    var color: Color { accent }
    var colors: [Color] { fills }
    /// A theme with its own windows (every one but Classic).
    var fancy: Bool { id != "classic" }
    var fill: AnyShapeStyle {
        fills.count > 1 ? AnyShapeStyle(LinearGradient(colors: fills, startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(fills[0])
    }
    func number(_ size: CGFloat, _ weight: Font.Weight? = nil) -> Font { numberFace.font(size, weight) }
    func head(_ size: CGFloat, _ weight: Font.Weight? = nil) -> Font { headFace.font(size, weight) }
    /// The time in the island and on cards, in the theme's own weight.
    func time(_ size: CGFloat) -> Font { numberFace.font(size * timeScale) }

    /// Classic's colors: the old plain-color skins, free for everyone.
    static let classicTints: [(id: String, name: String, color: Color)] = [
        ("green", "Green", Color(red: 0.21, green: 0.84, blue: 0.48)),
        ("ocean", "Ocean", Color(red: 0.25, green: 0.66, blue: 1.0)),
        ("sunset", "Sunset", Color(red: 1.0, green: 0.55, blue: 0.25)),
        ("violet", "Violet", Color(red: 0.66, green: 0.48, blue: 1.0)),
    ]

    /// The theme with this id (Classic if there isn't one), Classic in the given color.
    static func with(_ id: String, tint: String? = nil) -> ThemeLook {
        var t = all.first { $0.id == id } ?? all[0]
        if t.id == "classic", let c = classicTints.first(where: { $0.id == tint }), c.id != "green" {
            t.accent = c.color; t.fills = [c.color]; t.tint = c.id
        }
        return t
    }

    static let all: [ThemeLook] = [
        ThemeLook(id: "classic", name: "Classic", level: 1, accent: Color(red: 0.21, green: 0.84, blue: 0.48),
                  fills: [Color(red: 0.21, green: 0.84, blue: 0.48)]),
        ThemeLook(id: "tide", name: "Tide", level: 2, accent: Color(hex: 0x7BE7DB), fills: [Color(hex: 0x0F6B78), Color(hex: 0x3FB8B4), Color(hex: 0xA6F1E7)],
                  onAccent: Color(hex: 0x07323A), windowTop: Color(hex: 0x0F2F3A), windowBottom: Color(hex: 0x0A1E26), sidebar: Color(hex: 0x0A222B),
                  ink: Color(hex: 0xE3F5F2), wash: Color(hex: 0x0E606E, opacity: 0.8), numberFace: .system(.medium, .rounded),
                  headFace: .system(.semibold, .rounded), done: "Full. Nice work.", coverHead: "Let this one drift by", sound: "Bottle"),
        ThemeLook(id: "chalk", name: "Chalk", level: 3, accent: Color(hex: 0xF2EFE3), fills: [Color(hex: 0xF2EFE3)], onAccent: Color(hex: 0x22352B),
                  windowTop: Color(hex: 0x2A3F33), windowBottom: Color(hex: 0x23362B), sidebar: Color(hex: 0x1F3027), ink: Color(hex: 0xF2EFE3),
                  wash: Color(hex: 0x265C3E, opacity: 0.5), numberFace: .named("ChalkboardSE-Bold", lighter: "ChalkboardSE-Regular"),
                  headFace: .named("ChalkboardSE-Bold", lighter: "ChalkboardSE-Regular"), done: "Done. Gold star.",
                  coverHead: "Back to the board", sound: "Tink"),
        ThemeLook(id: "sumi", name: "Sumi", level: 4, accent: Color(hex: 0xD9432F), fills: [Color(hex: 0x1C1B19)], onAccent: Color(hex: 0xF3F1EA),
                  light: true, windowTop: Color(hex: 0xEFEEE9), windowBottom: Color(hex: 0xEBEAE4), sidebar: Color(hex: 0xE6E4DD), ink: Color(hex: 0x1C1B19),
                  numberFace: .system(.regular, .serif), headFace: .system(.medium, .serif), done: "Sealed. Nice work.",
                  coverHead: "One thing at a time", sound: "Pop"),
        ThemeLook(id: "metro", name: "Metro", level: 5, accent: Color(hex: 0x3A7BFF), fills: [Color(hex: 0x3A7BFF)], onAccent: .white,
                  windowTop: Color(hex: 0x1B1D22), windowBottom: Color(hex: 0x1B1D22), sidebar: Color(hex: 0x15171B), ink: Color(hex: 0xF2F4F7),
                  wash: Color(hex: 0x3A7BFF, opacity: 0.18), numberFace: .named("HelveticaNeue-Bold", lighter: "HelveticaNeue-Medium"),
                  headFace: .named("HelveticaNeue-Bold", lighter: "HelveticaNeue-Medium"), done: "Arrived. Nice work.",
                  coverHead: "This train doesn’t stop at {thing}", sound: "Glass"),
        ThemeLook(id: "lockdown", name: "Lockdown", level: 6, accent: Color(hex: 0xFFC81A), fills: [Color(hex: 0xFFC81A), Color(hex: 0xFF9A0D)],
                  onAccent: Color(hex: 0x15140F), windowTop: Color(hex: 0x1F1F1C), windowBottom: Color(hex: 0x1B1B18), sidebar: Color(hex: 0x171714),
                  ink: Color(hex: 0xF4EFE2), wash: Color(hex: 0xFFAA00, opacity: 0.2), numberFace: .system(.heavy, .default, wide: true),
                  headFace: .system(.heavy, .default, wide: true), upperHeads: true, done: "Unlocked. Nice work.", coverHead: "Locked down",
                  sound: "Funk", timeScale: 0.88),
        ThemeLook(id: "phosphor", name: "Phosphor", level: 7, accent: Color(hex: 0xFFB000), fills: [Color(hex: 0xFFB000)], onAccent: Color(hex: 0x140E04),
                  windowTop: Color(hex: 0x140E04), windowBottom: Color(hex: 0x120C03), sidebar: Color(hex: 0x0F0A03), ink: Color(hex: 0xFFC444),
                  wash: Color(hex: 0xFF8C00, opacity: 0.14), numberFace: .system(.medium, .monospaced), headFace: .system(.semibold, .monospaced),
                  status: "locked in", done: "session complete", coverHead: "blocked: {thing}", sound: "Tink", timeScale: 0.95),
        ThemeLook(id: "summit", name: "Summit", level: 8, accent: Color(hex: 0xFF9A4D), fills: [Color(hex: 0xFF9A4D)], onAccent: Color(hex: 0x2A1406),
                  windowTop: Color(hex: 0x19271F), windowBottom: Color(hex: 0x131D17), sidebar: Color(hex: 0x131D17), ink: Color(hex: 0xEEF2EA),
                  wash: Color(hex: 0x245434, opacity: 0.5), numberFace: .compact(.semibold), headFace: .compact(.bold), status: "Climbing",
                  done: "Summit. Nice work.", coverHead: "Stay on the trail", sound: "Ping"),
        ThemeLook(id: "blueprint", name: "Blueprint", level: 9, accent: Color(hex: 0xEAF3FF), fills: [Color(hex: 0xEAF3FF)], onAccent: Color(hex: 0x10407F),
                  windowTop: Color(hex: 0x10407F), windowBottom: Color(hex: 0x0E3A74), sidebar: Color(hex: 0x0C3468), ink: Color(hex: 0xEAF3FF),
                  wash: Color(hex: 0x1E5AC8, opacity: 0.4), numberFace: .system(.light, .monospaced), headFace: .system(.medium, .monospaced),
                  upperHeads: true, done: "Drawn to spec", coverHead: "Out of scope", sound: "Purr", timeScale: 0.95),
        ThemeLook(id: "fuse", name: "Fuse", level: 10, accent: Color(hex: 0xFF7A1A), fills: [Color(hex: 0xFFB547), Color(hex: 0xFF6A1A)],
                  onAccent: Color(hex: 0x2A1204), windowTop: Color(hex: 0x1E1A17), windowBottom: Color(hex: 0x221A14), sidebar: Color(hex: 0x171412),
                  ink: Color(hex: 0xF7EEE6), wash: Color(hex: 0xFF5C12, opacity: 0.32), numberFace: .system(.heavy, .rounded),
                  headFace: .system(.heavy, .default), done: "Burned clean. Nice work.", coverHead: "The fuse is still lit", sound: "Blow"),
        ThemeLook(id: "swiss", name: "Swiss", level: 11, accent: Color(hex: 0xE4002B), fills: [Color(hex: 0xE4002B)], onAccent: .white,
                  light: true, windowTop: Color(hex: 0xF3F3F0), windowBottom: Color(hex: 0xF3F3F0), sidebar: Color(hex: 0xE9E9E5), ink: Color(hex: 0x111111),
                  numberFace: .named("HelveticaNeue-Bold", lighter: "HelveticaNeue-Medium"),
                  headFace: .named("HelveticaNeue-Bold", lighter: "HelveticaNeue-Medium"), done: "Done.", coverHead: "Not now."),
        ThemeLook(id: "hourglass", name: "Hourglass", level: 12, accent: Color(hex: 0xE6B873), fills: [Color(hex: 0xB98B4A), Color(hex: 0xE6B873)],
                  onAccent: Color(hex: 0x2A1D0C), windowTop: Color(hex: 0x231B15), windowBottom: Color(hex: 0x18120E), sidebar: Color(hex: 0x1A140F),
                  ink: Color(hex: 0xF3E9DA), wash: Color(hex: 0x8C6432, opacity: 0.32), numberFace: .named("Optima-Bold", lighter: "Optima-Regular"),
                  headFace: .named("Optima-Bold", lighter: "Optima-Regular"), done: "All the sand ran. Nice work.", coverHead: "Let the sand run",
                  sound: "Glass"),
        ThemeLook(id: "vault", name: "Vault", level: 14, accent: Color(hex: 0xD8B26A), fills: [Color(hex: 0xEBCB88), Color(hex: 0xB78D42)],
                  onAccent: Color(hex: 0x2B2111), windowTop: Color(hex: 0x30353B), windowBottom: Color(hex: 0x24282D), sidebar: Color(hex: 0x23272B),
                  ink: Color(hex: 0xE8ECF0), wash: Color(hex: 0x6E7D8C, opacity: 0.3), numberFace: .system(.medium, .serif),
                  headFace: .system(.semibold, .serif), done: "Vault open. Nice work.", coverHead: "Sealed until {end}", sound: "Morse"),
        ThemeLook(id: "eclipse", name: "Eclipse", level: 17, accent: Color(hex: 0xFFDB8E), fills: [Color(hex: 0xFFE3A0)],
                  onAccent: Color(hex: 0x17142A), windowTop: Color(hex: 0x12132B), windowBottom: Color(hex: 0x0B0C1D), sidebar: Color(hex: 0x0D0E22),
                  ink: Color(hex: 0xECEAF7), wash: Color(hex: 0x40368C, opacity: 0.38), numberFace: .system(.thin, .default),
                  headFace: .system(.light, .default), done: "Totality. Nice work.", coverHead: "Totality at {end}", sound: "Submarine"),
    ]
}

// MARK: - Rings

/// A theme's ring. `.small` is the island and menu-bar size, `.big` has room for the theme's art in the middle
/// (padlock, dial, mountain), `.text` stays thin so a number fits inside.
struct ThemeRing: View {
    enum Face { case small, big, text }
    var look: ThemeLook
    var progress: Double
    var size: CGFloat
    var face: Face? = nil
    /// What's behind the ring: the moon in Eclipse, the dry-brush streaks in Sumi. Black in the island.
    var behind: Color? = nil
    /// Classic honors the caller's line width (lockin's own Ring did).
    var lineWidth: CGFloat? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let f = face ?? (size < 30 ? .small : .big)
        let light = scheme == .light
        let art = RingArt(look: look, p: min(1, max(0, progress)), face: f, light: light,
                          behind: behind ?? (light ? (look.windowTop ?? .white) : .black), lw: lineWidth.map { $0 / size * 100 })
        Canvas { ctx, sz in
            ctx.scaleBy(x: sz.width / 100, y: sz.height / 100)
            art.draw(&ctx)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private func pt(_ r: CGFloat, _ a: Double) -> CGPoint {
    CGPoint(x: 50 + r * CGFloat(sin(a * 2 * .pi)), y: 50 - r * CGFloat(cos(a * 2 * .pi)))
}
/// From a0 to a1 (0 is the top, 1 all the way round), clockwise.
private func arc(_ r: CGFloat, _ a0: Double, _ a1: Double) -> Path {
    var p = Path()
    let e = min(a1, a0 + 0.9999)
    guard e > a0 else { return p }
    p.addArc(center: CGPoint(x: 50, y: 50), radius: r, startAngle: .degrees(a0 * 360 - 90), endAngle: .degrees(e * 360 - 90), clockwise: false)
    return p
}
private func circle(_ r: CGFloat, _ c: CGPoint = CGPoint(x: 50, y: 50)) -> Path {
    Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
}
private func line(_ a: CGPoint, _ b: CGPoint) -> Path { var p = Path(); p.move(to: a); p.addLine(to: b); return p }
private func poly(_ pts: [(CGFloat, CGFloat)]) -> Path {
    var p = Path()
    p.addLines(pts.map { CGPoint(x: $0.0, y: $0.1) }); p.closeSubpath()
    return p
}
private let hourglassGlass: Path = {
    var p = Path()
    p.move(to: CGPoint(x: 30, y: 16)); p.addLine(to: CGPoint(x: 70, y: 16))
    p.addCurve(to: CGPoint(x: 53, y: 50), control1: CGPoint(x: 70, y: 34), control2: CGPoint(x: 56, y: 42))
    p.addCurve(to: CGPoint(x: 70, y: 84), control1: CGPoint(x: 56, y: 58), control2: CGPoint(x: 70, y: 66))
    p.addLine(to: CGPoint(x: 30, y: 84))
    p.addCurve(to: CGPoint(x: 47, y: 50), control1: CGPoint(x: 30, y: 66), control2: CGPoint(x: 44, y: 58))
    p.addCurve(to: CGPoint(x: 30, y: 16), control1: CGPoint(x: 44, y: 42), control2: CGPoint(x: 30, y: 34))
    p.closeSubpath()
    return p
}()

private struct RingArt {
    let look: ThemeLook
    let p: Double
    let face: ThemeRing.Face
    let light: Bool
    let behind: Color
    let lw: CGFloat?
    var small: Bool { face == .small }
    var text: Bool { face == .text }
    var big: Bool { face == .big }
    var track: Color { light ? .black.opacity(0.1) : .white.opacity(0.16) }

    func stroke(_ c: inout GraphicsContext, _ path: Path, _ color: Color, _ w: CGFloat, cap: CGLineCap = .round, dash: [CGFloat] = []) {
        c.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: cap, dash: dash))
    }

    func draw(_ c: inout GraphicsContext) {
        switch look.id {
        case "tide": tide(&c)
        case "chalk": chalk(&c)
        case "sumi": sumi(&c)
        case "metro": metro(&c)
        case "lockdown": lockdown(&c)
        case "phosphor": phosphor(&c)
        case "summit": summit(&c)
        case "blueprint": blueprint(&c)
        case "fuse": fuse(&c)
        case "swiss": swiss(&c)
        case "hourglass": hourglass(&c)
        case "vault": vault(&c)
        case "eclipse": eclipse(&c)
        default: classic(&c)
        }
    }

    func classic(_ c: inout GraphicsContext) {
        let w = lw ?? 11, r = 46.5 - w / 2
        stroke(&c, circle(r), track, w)
        if p > 0 { stroke(&c, arc(r, 0, max(p, 0.001)), look.accent, w) }
    }

    /// A round glass; the water level is the progress.
    func tide(_ c: inout GraphicsContext) {
        let foam = Color(hex: 0xA9F2E8), mid = Color(hex: 0x2FA9AE), deep = Color(hex: 0x0C5866)
        if text {
            stroke(&c, circle(42), foam.opacity(0.14), 9)
            if p > 0 { stroke(&c, arc(42, 0, p), foam, 9) }
            return
        }
        c.fill(circle(40), with: .color(Color(hex: 0xA6F0E6, opacity: 0.08)))
        var water = c
        water.clip(to: circle(40))
        let y = 92 - CGFloat(p) * 84
        var wave = Path()
        wave.move(to: CGPoint(x: -10, y: y))
        var x: CGFloat = -10, up = true
        while x < 110 {
            wave.addQuadCurve(to: CGPoint(x: x + 25, y: y), control: CGPoint(x: x + 12.5, y: y + (up ? -6 : 6)))
            x += 25; up.toggle()
        }
        wave.addLine(to: CGPoint(x: x, y: 120)); wave.addLine(to: CGPoint(x: -10, y: 120)); wave.closeSubpath()
        water.fill(wave, with: .linearGradient(Gradient(stops: [.init(color: foam, location: 0), .init(color: mid, location: 0.28), .init(color: deep, location: 1)]),
                                               startPoint: CGPoint(x: 50, y: y - 4), endPoint: CGPoint(x: 50, y: y + 70)))
        stroke(&c, circle(45.5), foam.opacity(0.9), small ? 7 : 4.5)
    }

    /// Chalk: a stroke with the board showing through in flecks.
    func chalk(_ c: inout GraphicsContext) {
        let ink = look.accent, w: CGFloat = small ? 13 : text ? 7 : 10, r: CGFloat = text ? 43 : 41
        stroke(&c, circle(r), ink.opacity(small ? 0.18 : 0.13), w)
        guard p > 0 else { return }
        stroke(&c, arc(r, 0, p), ink.opacity(0.94), w)
        if !small {
            stroke(&c, arc(r, 0, p), behind.opacity(0.42), w * 0.5, cap: .butt, dash: [0.8, 2.2, 1.4, 3.1, 0.6, 1.7])
            stroke(&c, arc(r + w * 0.4, 0, p), behind.opacity(0.35), w * 0.18, cap: .butt, dash: [3, 2, 1, 4])
        }
    }

    /// An ensō: one brushed circle closing as you go.
    func sumi(_ c: inout GraphicsContext) {
        let ink = light ? Color(hex: 0x1C1B19) : Color(hex: 0xECE8DF)
        let a0 = -0.05, end = a0 + 0.015 + p * 0.94, mid = max(a0 + 0.01, end - 0.08)
        let w: CGFloat = small ? 15 : 12
        stroke(&c, circle(40), ink.opacity(0.13), 2, dash: [1, 5])
        guard p > 0.003 else { return }
        stroke(&c, arc(40, a0, mid), ink, w)
        stroke(&c, arc(40, mid - 0.01, end), ink, w * 0.55)
        if !small {   // a second pass of the brush for an uneven edge, and dry streaks where the ink ran thin
            stroke(&c, arc(40.9, a0 + 0.02, mid - 0.03), ink, w * 0.8)
            stroke(&c, arc(36.4, a0 + 0.04, mid - 0.02), behind.opacity(0.6), 1.2, cap: .butt, dash: [11, 4, 3, 8])
            stroke(&c, arc(43.6, a0 + 0.1, mid - 0.05), behind.opacity(0.5), 1, cap: .butt, dash: [5, 9, 14, 5])
        }
    }

    /// A subway line: four stations, and the train between them.
    func metro(_ c: inout GraphicsContext) {
        let L = look.accent, r: CGFloat = text ? 43 : 41, w: CGFloat = small ? 13 : text ? 6 : 9
        stroke(&c, circle(r), track, w)
        if p > 0 { stroke(&c, arc(r, 0, p), L, w) }
        // Right at a station the train is drawn as that station, so the two don't pile up.
        let at: Double? = p > 0 && p < 1 ? [0, 0.25, 0.5, 0.75, 1].first { abs(p - $0) < 0.05 } : nil
        if !small {
            for q in [0, 0.25, 0.5, 0.75] {
                let here = at.map { $0.truncatingRemainder(dividingBy: 1) == q } ?? false
                let o = pt(r, q), rr: CGFloat = here ? (text ? 6 : 8) : (text ? 4.2 : 5.6)
                c.fill(circle(rr, o), with: .color(.white))
                stroke(&c, circle(rr, o), here || q <= p + 1e-6 ? L : Color(hex: 0x5A616E), here ? (text ? 3.5 : 4.5) : (text ? 2.2 : 2.8))
            }
        }
        if p > 0 && p < 1 && (small || at == nil) {
            let o = pt(r, p), rr: CGFloat = small ? 10 : 7.5
            c.fill(circle(rr, o), with: .color(.white))
            stroke(&c, circle(rr, o), L, small ? 6 : 4)
        }
    }

    /// Hazard tape, and a padlock that pops open at the end.
    func lockdown(_ c: inout GraphicsContext) {
        let A = look.accent, dark = Color(hex: 0x15140F)
        stroke(&c, circle(41), A.opacity(0.17), 13, cap: .butt)
        if p > 0 {
            var band = c
            band.clip(to: arc(41, 0, p).strokedPath(StrokeStyle(lineWidth: 13, lineCap: .butt)))
            band.fill(Path(CGRect(x: 0, y: 0, width: 100, height: 100)), with: .color(A))
            let sw: CGFloat = small ? 16 : 10
            var stripes = Path()
            for x in stride(from: CGFloat(-100), to: 200, by: sw) {
                stripes.addPath(poly([(x, 0), (x + sw / 2, 0), (x + sw / 2 - 100, 100), (x - 100, 100)]))
            }
            band.fill(stripes, with: .color(dark))
        }
        guard big else { return }
        c.fill(Path(roundedRect: CGRect(x: 37, y: 47, width: 26, height: 21), cornerRadius: 4), with: .color(A))
        var shackle = Path()
        shackle.move(to: CGPoint(x: 42, y: 47)); shackle.addLine(to: CGPoint(x: 42, y: 40))
        shackle.addArc(center: CGPoint(x: 50, y: 40), radius: 8, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
        shackle.addLine(to: CGPoint(x: 58, y: 47))
        if p >= 1 {   // done: unlocked
            shackle = shackle.applying(CGAffineTransform(translationX: -58, y: -47)
                .concatenating(CGAffineTransform(rotationAngle: 28 * .pi / 180)).concatenating(CGAffineTransform(translationX: 58, y: 41)))
        }
        stroke(&c, shackle, A, 4.5)
        c.fill(circle(2.6, CGPoint(x: 50, y: 56.5)), with: .color(dark))
    }

    /// 24 lit segments, like an old meter.
    func phosphor(_ c: inout GraphicsContext) {
        let A = look.accent
        var g = c
        if !small { g.addFilter(.shadow(color: A.opacity(0.65), radius: 2)) }
        for i in 0..<24 {
            let on = Double(i + 1) / 24 <= p + 1e-6, part = !on && Double(i) / 24 < p
            stroke(&g, arc(41, Double(i) / 24 + 0.007, Double(i + 1) / 24 - 0.007), A.opacity(on ? 1 : part ? 0.5 : 0.14), 12, cap: .butt)
        }
    }

    /// A trail up a mountain, a flag at the top when you finish.
    func summit(_ c: inout GraphicsContext) {
        let A = look.accent, G = Color(hex: 0xA0C8A5), r: CGFloat = text ? 43 : 41, w: CGFloat = small ? 13 : text ? 5 : 7
        if small { stroke(&c, circle(r), G.opacity(0.22), w) } else { stroke(&c, circle(r), G.opacity(0.6), 2.6, dash: [5, 5]) }
        if big {
            c.fill(poly([(24, 68), (40, 44), (47, 53), (58, 36), (76, 68)]), with: .color(G.opacity(0.22)))
            c.fill(poly([(53.4, 43), (58, 36), (62.6, 43), (60, 41.5), (58, 43.5), (55.8, 41.5)]), with: .color(Color(hex: 0xEEF2EA, opacity: 0.8)))
            if p >= 1 {   // done: the flag goes in on the peak
                stroke(&c, line(CGPoint(x: 58, y: 37), CGPoint(x: 58, y: 17)), Color(hex: 0xEEF2EA), 2)
                c.fill(poly([(59, 17), (72, 21), (59, 25)]), with: .color(A))
            }
        }
        if p > 0 { stroke(&c, arc(r, 0, p), A, w) }
        if !small && p < 1 {
            let top = 50 - r
            c.fill(poly([(45.5, top + 3), (50, top - 3), (54.5, top + 3)]), with: .color(G.opacity(0.85)))
        }
        if p > 0 && p < 1 {
            let o = pt(r, p), rr: CGFloat = small ? 9 : 5.5
            c.fill(circle(rr, o), with: .color(.white))
            stroke(&c, circle(rr, o), A, small ? 5 : 3)
        }
    }

    /// A drafted arc: construction circle, tick marks, end stops.
    func blueprint(_ c: inout GraphicsContext) {
        let C = look.accent
        if small {
            stroke(&c, circle(41), C.opacity(0.2), 12, cap: .butt)
            if p > 0 { stroke(&c, arc(41, 0, p), C, 12, cap: .butt) }
            return
        }
        let r: CGFloat = 40
        stroke(&c, circle(r), C.opacity(0.4), 1, cap: .butt, dash: [3, 3])
        for i in 0..<12 {
            let a = Double(i) / 12
            stroke(&c, line(pt(r + 3, a), pt(r + (i % 3 == 0 ? 9.5 : 6.5), a)), C.opacity(0.6), 1.2, cap: .butt)
        }
        if p > 0 {
            stroke(&c, arc(r, 0, p), C, text ? 4 : 5, cap: .butt)
            for a in [0, min(p, 0.9999)] { stroke(&c, line(pt(r - 6, a), pt(r + 6, a)), C, 1.6, cap: .butt) }
        }
        if big {
            stroke(&c, line(CGPoint(x: 50, y: 36), CGPoint(x: 50, y: 64)), C.opacity(0.45), 1, cap: .butt)
            stroke(&c, line(CGPoint(x: 36, y: 50), CGPoint(x: 64, y: 50)), C.opacity(0.45), 1, cap: .butt)
            stroke(&c, circle(5), C.opacity(0.6), 1)
        }
    }

    /// A lit fuse: rope ahead of the spark, ash behind it.
    func fuse(_ c: inout GraphicsContext) {
        let A = look.accent, spark = Color(hex: 0xFFC24A)
        if p < 1 {
            stroke(&c, arc(41, p, 1), Color(hex: 0x6E5030), 10, cap: .butt)
            stroke(&c, arc(41, p, 1), Color(hex: 0xCFA770), 10, cap: .butt, dash: [6, 3])
        }
        if p > 0 && p < 1 { stroke(&c, arc(41, 0, p), Color(hex: 0x6A615B), 3.2, dash: [2, 3.5]) }
        if p >= 1 {
            stroke(&c, circle(41), A.opacity(0.75), 4)
            stroke(&c, circle(41), spark, 1.4, cap: .butt, dash: [2, 4])
            return
        }
        let o = pt(41, p), R: CGFloat = small ? 17 : 12
        c.fill(circle(R, o), with: .radialGradient(Gradient(stops: [
            .init(color: Color(hex: 0xFFFBEA), location: 0), .init(color: spark, location: 0.32),
            .init(color: A.opacity(0.55), location: 0.68), .init(color: A.opacity(0), location: 1)]), center: o, startRadius: 0, endRadius: R))
        c.fill(circle(small ? 5.5 : 3.4, o), with: .color(Color(hex: 0xFFFDF5)))
    }

    /// A thick ring, a red arc; done, a solid red disc.
    func swiss(_ c: inout GraphicsContext) {
        if p >= 1 && !text { c.fill(circle(small ? 49 : 47), with: .color(look.accent)); return }
        let tr = light ? Color.black.opacity(0.12) : Color.white.opacity(0.2)
        let w: CGFloat = small ? 16 : text ? 8 : 14, r: CGFloat = text ? 44 : 41
        stroke(&c, circle(r), tr, w, cap: .butt)
        if p > 0 { stroke(&c, arc(r, 0, p), look.accent, w, cap: .butt) }
    }

    /// An hourglass: the sand runs down as you work; done, it's flipped over for the next one.
    func hourglass(_ c: inout GraphicsContext) {
        let S = Color(hex: 0xE6B873), G = Color(hex: 0xF3E9DA), W = Color(hex: 0x9A6B3F)
        if text {
            stroke(&c, circle(43), S.opacity(0.16), 6)
            if p > 0 { stroke(&c, arc(43, 0, p), S, 6) }
            return
        }
        let q = p >= 1 ? 0 : p
        let topH = CGFloat(1 - q) * 30, botH = CGFloat(q) * 30, cap: CGFloat = small ? 10 : 7
        c.fill(hourglassGlass, with: .color(G.opacity(0.07)))
        var sand = c
        sand.clip(to: hourglassGlass)
        if topH > 0.3 { sand.fill(Path(CGRect(x: 0, y: 50 - topH, width: 100, height: topH)), with: .color(S)) }
        if botH > 0.3 {
            var m = Path()
            m.move(to: CGPoint(x: 0, y: 86)); m.addLine(to: CGPoint(x: 0, y: 84 - botH))
            m.addQuadCurve(to: CGPoint(x: 100, y: 84 - botH), control: CGPoint(x: 50, y: 84 - botH - 9))
            m.addLine(to: CGPoint(x: 100, y: 86)); m.closeSubpath()
            sand.fill(m, with: .color(S))
        }
        if q > 0 && q < 1 { sand.fill(Path(CGRect(x: 49.1, y: 48, width: 1.8, height: 38 - botH)), with: .color(S)) }
        stroke(&c, hourglassGlass, G.opacity(0.75), small ? 5 : 2.4)
        c.fill(Path(roundedRect: CGRect(x: 22, y: 16 - cap, width: 56, height: cap), cornerRadius: 3), with: .color(W))
        c.fill(Path(roundedRect: CGRect(x: 22, y: 84, width: 56, height: cap), cornerRadius: 3), with: .color(W))
    }

    /// A combination dial that turns as time passes, with a brass edge for progress.
    func vault(_ c: inout GraphicsContext) {
        let A = look.accent, steel = Color(hex: 0xC9D1DA)
        if text {
            stroke(&c, circle(43), steel.opacity(0.16), 7)
            if p > 0 { stroke(&c, arc(43, 0, p), A, 7) }
            return
        }
        let w: CGFloat = small ? 9 : 5, R: CGFloat = small ? 34 : 39
        stroke(&c, circle(45.5), steel.opacity(0.16), w)
        if p > 0 { stroke(&c, arc(45.5, 0, p), A, w) }
        c.fill(circle(R), with: .radialGradient(Gradient(colors: [Color(hex: 0x5E6670), Color(hex: 0x1D2125)]),
                                               center: CGPoint(x: 42, y: 38), startRadius: 0, endRadius: 58))
        stroke(&c, circle(R), steel.opacity(0.45), 1)
        var dial = c
        dial.translateBy(x: 50, y: 50); dial.rotate(by: .degrees(-p * 360)); dial.translateBy(x: -50, y: -50)
        if big {
            for i in 0..<60 {
                let long = i % 5 == 0, a = Double(i) / 60
                stroke(&dial, line(pt(long ? 26 : 30, a), pt(35, a)), steel.opacity(long ? 0.85 : 0.4), long ? 1.8 : 1, cap: .butt)
            }
            dial.fill(circle(15), with: .color(Color(hex: 0x2A2F34)))
            stroke(&dial, circle(15), steel.opacity(0.55), 1)
            dial.fill(Path(roundedRect: CGRect(x: 48.6, y: 36, width: 2.8, height: 11), cornerRadius: 1.4), with: .color(steel.opacity(0.85)))
            c.fill(poly([(45.5, 10.5), (54.5, 10.5), (50, 17.5)]), with: .color(A))
        } else {
            dial.fill(Path(roundedRect: CGRect(x: 47, y: 22, width: 6, height: 16), cornerRadius: 3), with: .color(steel.opacity(0.7)))
        }
    }

    /// The moon slides over the sun; the corona brightens; the end is totality.
    func eclipse(_ c: inout GraphicsContext) {
        let corona = Color(hex: 0xFFE3A0)
        if text {
            stroke(&c, circle(43), (light ? Color.black : .white).opacity(0.1), 3)
            if p > 0 { stroke(&c, arc(43, 0, p), corona, 3) }
            var g = c
            g.addFilter(.shadow(color: corona.opacity(0.9), radius: 3))
            g.fill(circle(5, pt(43, p)), with: .color(Color(hex: 0xFFF8E4)))
            return
        }
        var sky = c
        sky.clip(to: circle(50))
        sky.opacity = 0.3 + 0.7 * p
        sky.fill(circle(50), with: .radialGradient(Gradient(stops: [
            .init(color: corona, location: 0.52), .init(color: corona.opacity(0.6), location: 0.6),
            .init(color: corona.opacity(0.2), location: 0.78), .init(color: corona.opacity(0), location: 1)]),
            center: CGPoint(x: 50, y: 50), startRadius: 0, endRadius: 50))
        sky.opacity = 1
        sky.fill(circle(27), with: .color(Color(hex: 0xFFF4DA)))
        sky.fill(circle(28.2, CGPoint(x: 50 + CGFloat(1 - p) * 60, y: 50)), with: .color(behind))
    }
}

// MARK: - Bars

/// A theme's progress bar (the island's hover row, the Live Activity, the session banner).
struct ThemeBar: View {
    var look: ThemeLook
    var progress: Double
    var height: CGFloat = 3
    @Environment(\.colorScheme) private var scheme
    /// Sumi's ink is black: on the black island it's drawn in paper white.
    private var shown: ThemeLook {
        var l = look
        if l.light && scheme == .dark { l.fills = [Color(hex: 0xECE8DF)] }
        return l
    }
    var body: some View {
        let p = min(1, max(0, progress)), h = height, look = shown
        Canvas { c, sz in
            let w = sz.width, y = sz.height / 2, x = max(2, w * p)
            func capsule(_ x0: CGFloat, _ x1: CGFloat, _ hh: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: x0, y: y - hh / 2, width: max(0, x1 - x0), height: hh), cornerRadius: hh / 2)
            }
            switch look.id {
            case "metro":
                c.fill(capsule(0, w, h), with: .color(.white.opacity(0.14)))
                c.fill(capsule(0, x, h), with: .color(look.accent))
                for q in [0.25, 0.5, 0.75] {
                    let r = h * 1.1, o = CGPoint(x: w * q, y: y)
                    c.fill(Path(ellipseIn: CGRect(x: o.x - r, y: o.y - r, width: 2 * r, height: 2 * r)), with: .color(.white))
                    c.stroke(Path(ellipseIn: CGRect(x: o.x - r, y: o.y - r, width: 2 * r, height: 2 * r)),
                             with: .color(q <= p ? look.accent : Color(hex: 0x5A616E)), lineWidth: h * 0.55)
                }
            case "lockdown":
                let hh = h * 2
                c.fill(Path(CGRect(x: 0, y: y - hh / 2, width: w, height: hh)), with: .color(look.accent.opacity(0.13)))
                var band = c
                band.clip(to: Path(CGRect(x: 0, y: y - hh / 2, width: x, height: hh)))
                band.fill(Path(CGRect(x: 0, y: y - hh / 2, width: x, height: hh)), with: .color(look.accent))
                var stripes = Path()
                for s in stride(from: CGFloat(-20), to: w + 20, by: 12) {
                    stripes.addPath(poly([(s, y - hh / 2), (s + 6, y - hh / 2), (s + 6 - hh, y + hh / 2), (s - hh, y + hh / 2)]))
                }
                band.fill(stripes, with: .color(Color(hex: 0x15140F)))
            case "fuse":
                c.fill(capsule(0, w, h * 1.6), with: .color(Color(hex: 0xCFA770)))
                c.fill(capsule(0, x, h * 1.6), with: .color(Color(hex: 0x4A4440)))
                if p < 1 {
                    let r = h * 2.6
                    c.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .radialGradient(
                        Gradient(colors: [Color(hex: 0xFFFDF2), Color(hex: 0xFFC24A), Color(hex: 0xFF7A1A, opacity: 0)]),
                        center: CGPoint(x: x, y: y), startRadius: 0, endRadius: r))
                }
            case "eclipse":
                c.fill(Path(CGRect(x: 0, y: y - 0.75, width: w, height: 1.5)), with: .color(.white.opacity(0.12)))
                c.fill(Path(CGRect(x: 0, y: y - 0.75, width: x, height: 1.5)),
                       with: .linearGradient(Gradient(colors: [Color(hex: 0xFFE3A0, opacity: 0.2), Color(hex: 0xFFE3A0)]),
                                             startPoint: .zero, endPoint: CGPoint(x: x, y: 0)))
                var g = c
                g.addFilter(.shadow(color: Color(hex: 0xFFDC96), radius: 4))
                g.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5)), with: .color(Color(hex: 0xFFF6DC)))
            case "summit", "blueprint":
                let dash: [CGFloat] = look.id == "summit" ? [5, 4] : [1, 9]
                c.stroke(line(CGPoint(x: 0, y: y), CGPoint(x: w, y: y)), with: .color(look.id == "summit" ? Color(hex: 0xA0C8A5, opacity: 0.5) : look.accent.opacity(0.55)),
                         style: StrokeStyle(lineWidth: look.id == "summit" ? h * 0.8 : h * 2.4, dash: dash))
                c.fill(capsule(0, x, h), with: .color(look.accent))
            case "phosphor":
                let n = 26, k = Int((p * Double(n)).rounded()), cell = w / CGFloat(n)
                for i in 0..<n {
                    c.fill(Path(CGRect(x: CGFloat(i) * cell + 0.5, y: y - h, width: cell - 1, height: h * 2)),
                           with: .color(look.accent.opacity(i < k ? 1 : 0.15)))
                }
            default:
                c.fill(capsule(0, w, h), with: .color(.white.opacity(0.12)))
                let fill = look.fills.count > 1 ? GraphicsContext.Shading.linearGradient(Gradient(colors: look.fills), startPoint: .zero, endPoint: CGPoint(x: w, y: 0))
                                                : .color(look.fills[0])
                c.fill(look.id == "swiss" || look.id == "vault" ? Path(CGRect(x: 0, y: y - h / 2, width: x, height: h)) : capsule(0, x, h), with: fill)
            }
        }
        .frame(height: max(height * 2.6, 6))
        .accessibilityHidden(true)
    }
}

// MARK: - Finish

/// What a theme shows when a session is done: its ring, closed, with its own mark (a check, a seal, a flag).
struct ThemeFinish: View {
    var look: ThemeLook
    var size: CGFloat = 34
    @State private var shown = false
    var body: some View {
        ZStack {
            switch look.id {
            case "classic":
                Circle().fill(look.accent)
                Image(systemName: "checkmark").font(.system(size: size * 0.42, weight: .heavy)).foregroundStyle(look.onAccent)
            case "sumi":
                ThemeRing(look: look, progress: 1, size: size, face: .big)
                RoundedRectangle(cornerRadius: size * 0.07).fill(look.accent).frame(width: size * 0.36, height: size * 0.36)
                    .rotationEffect(.degrees(-7)).offset(x: size * 0.36, y: size * 0.32)
            case "lockdown", "summit", "swiss", "hourglass", "vault", "eclipse":
                ThemeRing(look: look, progress: 1, size: size, face: .big)
            default:
                ThemeRing(look: look, progress: 1, size: size, face: .text)
                Image(systemName: "checkmark").font(.system(size: size * 0.38, weight: .bold)).foregroundStyle(look.accent)
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(shown ? 1 : 0.4).opacity(shown ? 1 : 0)
        .onAppear { withAnimation(.spring(response: 0.42, dampingFraction: 0.6)) { shown = true } }
    }
}

// MARK: - Window texture

/// A theme's texture over its window background: water, chalk dust, paper, the metro stripe, hazard tape,
/// scanlines, map contours, a drafting grid, embers, brushed steel, a sunrise glow.
struct ThemeTexture: View {
    var look: ThemeLook
    /// The sidebar gets the quieter version (no ledge, no dial).
    var sidebar = false
    var body: some View {
        let look = self.look, sidebar = self.sidebar
        Canvas { c, sz in
            let W = sz.width, H = sz.height
            func seeded(_ i: Int, _ k: Double) -> CGFloat { CGFloat((sin(Double(i) * k) + 1) / 2) }
            switch look.id {
            case "tide":
                var wave = Path()
                let y = H - 26
                wave.move(to: CGPoint(x: 0, y: y))
                var x: CGFloat = 0, up = true
                while x < W { wave.addQuadCurve(to: CGPoint(x: x + 50, y: y), control: CGPoint(x: x + 25, y: y + (up ? -10 : 10))); x += 50; up.toggle() }
                wave.addLine(to: CGPoint(x: x, y: H)); wave.addLine(to: CGPoint(x: 0, y: H)); wave.closeSubpath()
                c.fill(wave, with: .color(Color(hex: 0x33A7AE, opacity: 0.12)))
            case "chalk", "sumi":
                let dots = Int(W * H / (look.id == "chalk" ? 260 : 340))
                let col: Color = look.id == "chalk" ? .white : Color(hex: 0x403830)
                for i in 0..<dots {
                    let x = seeded(i, 12.9898) * W, y = seeded(i, 78.233) * H, r = 0.4 + seeded(i, 3.7) * 1.1
                    if look.id == "sumi" {   // paper fibers: short thin strokes
                        let a = Double(seeded(i, 5.1)) * .pi
                        c.stroke(line(CGPoint(x: x, y: y), CGPoint(x: x + CGFloat(cos(a)) * r * 5, y: y + CGFloat(sin(a)) * r * 5)),
                                 with: .color(col.opacity(0.06)), lineWidth: 0.6)
                    } else {
                        c.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)), with: .color(col.opacity(0.03 + 0.05 * Double(seeded(i, 9.3)))))
                    }
                }
                if look.id == "chalk" {
                    c.fill(Path(ellipseIn: CGRect(x: -W * 0.1, y: -H * 0.2, width: W * 0.8, height: H * 0.7)),
                           with: .radialGradient(Gradient(colors: [.white.opacity(0.05), .white.opacity(0)]), center: CGPoint(x: W * 0.3, y: H * 0.15),
                                                 startRadius: 0, endRadius: W * 0.45))
                    if !sidebar {   // the chalk ledge
                        c.fill(Path(CGRect(x: 0, y: H - 9, width: W, height: 9)),
                               with: .linearGradient(Gradient(colors: [Color(hex: 0x80593A), Color(hex: 0x5A3D24)]),
                                                     startPoint: CGPoint(x: 0, y: H - 9), endPoint: CGPoint(x: 0, y: H)))
                    }
                }
            case "metro":
                c.fill(Path(CGRect(x: 0, y: 0, width: W, height: 6)), with: .color(look.accent))
            case "lockdown":
                if sidebar {
                    var edge = c
                    edge.clip(to: Path(CGRect(x: W - 6, y: 0, width: 6, height: H)))
                    edge.fill(Path(CGRect(x: W - 6, y: 0, width: 6, height: H)), with: .color(look.accent.opacity(0.85)))
                    var s = Path()
                    for y in stride(from: CGFloat(-20), to: H + 20, by: 14) { s.addPath(poly([(W - 6, y), (W - 6, y + 7), (W, y + 13), (W, y + 6)])) }
                    edge.fill(s, with: .color(Color(hex: 0x15140F, opacity: 0.85)))
                } else {
                    var s = Path()
                    for x in stride(from: -H, to: W + H, by: 32) { s.addPath(poly([(x, 0), (x + 16, 0), (x + 16 - H, H), (x - H, H)])) }
                    c.fill(s, with: .color(look.accent.opacity(0.025)))
                }
            case "phosphor":
                var lines = Path()
                for y in stride(from: CGFloat(2), to: H, by: 3) { lines.addRect(CGRect(x: 0, y: y, width: W, height: 1)) }
                c.fill(lines, with: .color(.black.opacity(0.18)))
            case "summit":
                let G = Color(hex: 0x91B896, opacity: 0.11)
                for (cx, cy, rot) in [(0.2, 0.25, -14.0), (0.82, 0.78, 20.0), (0.55, 1.05, 6.0)] {
                    for k in 1...5 {
                        let rx = CGFloat(k) * 34, ry = CGFloat(k) * 22
                        var g = c
                        g.translateBy(x: W * cx, y: H * cy); g.rotate(by: .degrees(rot))
                        g.stroke(Path(ellipseIn: CGRect(x: -rx, y: -ry, width: 2 * rx, height: 2 * ry)), with: .color(G), lineWidth: 1.2)
                    }
                }
            case "blueprint":
                var grid = Path()
                for x in stride(from: CGFloat(0), to: W, by: 20) { grid.addRect(CGRect(x: x, y: 0, width: 1, height: H)) }
                for y in stride(from: CGFloat(0), to: H, by: 20) { grid.addRect(CGRect(x: 0, y: y, width: W, height: 1)) }
                c.fill(grid, with: .color(Color(hex: 0xEAF3FF, opacity: 0.07)))
            case "fuse":
                c.fill(Path(CGRect(x: 0, y: 0, width: W, height: H)), with: .radialGradient(
                    Gradient(colors: [Color(hex: 0xFF6E1E, opacity: 0.2), Color(hex: 0xFF6E1E, opacity: 0)]),
                    center: CGPoint(x: W / 2, y: H * 1.1), startRadius: 0, endRadius: max(W, H) * 0.6))
            case "vault":
                var brushed = Path()
                for (k, y) in stride(from: CGFloat(0), to: H, by: 3).enumerated() where k % 3 == 0 { brushed.addRect(CGRect(x: 0, y: y, width: W, height: 1)) }
                c.fill(brushed, with: .color(.white.opacity(0.03)))
            case "eclipse":
                c.fill(Path(CGRect(x: 0, y: 0, width: W, height: H)), with: .radialGradient(
                    Gradient(colors: [Color(hex: 0xFFD68C, opacity: 0.12), Color(hex: 0xFFD68C, opacity: 0)]),
                    center: CGPoint(x: W, y: 0), startRadius: 0, endRadius: max(W, H) * 0.6))
            case "hourglass":
                c.fill(Path(CGRect(x: 0, y: 0, width: W, height: H)), with: .radialGradient(
                    Gradient(colors: [Color(hex: 0xE6B873, opacity: 0.06), Color(hex: 0xE6B873, opacity: 0)]),
                    center: CGPoint(x: W * 0.3, y: 0), startRadius: 0, endRadius: max(W, H) * 0.7))
            default: break
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
