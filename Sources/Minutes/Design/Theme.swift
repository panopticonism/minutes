import AppKit
import MinutesCore
import SwiftUI

// Security tint: the inside of a confidential envelope. Cobalt shell with a fine wave-line tint,
// paper or envelope-ink workspace, one stamp vermilion. Native controls everywhere.

extension Color {
    /// A colour with separate Light and Dark values (and a stronger one for Increase Contrast).
    init(light: NSColor, dark: NSColor, highContrastLight: NSColor? = nil, highContrastDark: NSColor? = nil) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            switch match {
            case .accessibilityHighContrastAqua: return highContrastLight ?? light
            case .accessibilityHighContrastDarkAqua: return highContrastDark ?? dark
            case .darkAqua: return dark
            default: return light
            }
        })
    }

    init(hex: UInt32) {
        self.init(nsColor: NSColor(hex: hex))
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

enum Palette {
    // Shell: the tinted envelope lining.
    // The envelope lining: bright cobalt in Light, a deep navy in Dark so it sits with the ink workspace.
    static let cobalt = Color(light: NSColor(hex: 0x1E3A9E), dark: NSColor(hex: 0x16224F))
    static let tintLine = Color(light: NSColor(hex: 0x2846AA), dark: NSColor(hex: 0x1B295C))
    static let onCobalt = Color.white
    static let onCobaltSecondary = Color(hex: 0xC3CEF2)
    /// Selected sidebar row: a lifted cobalt rather than the system blue.
    static let selectionOnCobalt = Color(hex: 0x4A66E8)

    /// Control tint (buttons, segmented controls, focus): cobalt, lifted in Dark so it stays legible.
    static let accent = Color(light: NSColor(hex: 0x2443B3), dark: NSColor(hex: 0x4A66E8))

    // Workspace.
    static let paper = Color(light: NSColor(hex: 0xFFFFFF), dark: NSColor(hex: 0x0D1226))
    static let paperRaised = Color(light: NSColor(hex: 0xF4F6FC), dark: NSColor(hex: 0x141B36))
    static let rule = Color(light: NSColor(hex: 0xDCE2F2), dark: NSColor(hex: 0x252E52))
    static let ink = Color(light: NSColor(hex: 0x111A3D), dark: NSColor(hex: 0xE8ECFA))
    static let inkSecondary = Color(light: NSColor(hex: 0x4C5884), dark: NSColor(hex: 0x9AA6D0),
                                    highContrastLight: NSColor(hex: 0x2E3966), highContrastDark: NSColor(hex: 0xC4CDEB))
    static let inkTertiary = Color(light: NSColor(hex: 0x7C86AB), dark: NSColor(hex: 0x6B77A3),
                                   highContrastLight: NSColor(hex: 0x4C5884), highContrastDark: NSColor(hex: 0x9AA6D0))

    // Speakers: the user's own ink, and cheque green for everyone else.
    static let me = Color(light: NSColor(hex: 0x2443B3), dark: NSColor(hex: 0x8EA6FF))
    static let them = Color(light: NSColor(hex: 0x0B7461), dark: NSColor(hex: 0x5BD2B5))

    // The stamp: recording and destructive actions only.
    static let vermilion = Color(light: NSColor(hex: 0xC9321A), dark: NSColor(hex: 0xFF6A4D))

    static func speaker(_ s: Speaker) -> Color { s == .me ? me : them }

    /// More voices on the other side: amber, violet, rose, teal, then round again.
    static let moreVoices: [Color] = [
        Color(light: NSColor(hex: 0x8F5500), dark: NSColor(hex: 0xF2B45A)),
        Color(light: NSColor(hex: 0x6B3FB3), dark: NSColor(hex: 0xB89BFF)),
        Color(light: NSColor(hex: 0xA8326E), dark: NSColor(hex: 0xFF8FC4)),
        Color(light: NSColor(hex: 0x1F6F8B), dark: NSColor(hex: 0x6CC6E6)),
    ]

    static func voice(_ key: String) -> Color {
        if key == "me" { return me }
        guard key.hasPrefix("them-"), let n = Int(key.dropFirst(5)), n >= 2 else { return them }
        return moreVoices[(n - 2) % moreVoices.count]
    }
}

// MARK: - The tint

/// The security-tint pattern: rows of fine waves, alternate rows half a period apart, which is what
/// gives envelope linings their woven, unreadable look. Drawn once into a tile and repeated.
struct TintPattern: View {
    var line: Color = Palette.tintLine
    var ground: Color = Palette.cobalt
    var spacing: CGFloat = 7
    var amplitude: CGFloat = 1.6
    var period: CGFloat = 14

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(ground))
            var y: CGFloat = 0
            var row = 0
            while y < size.height + spacing {
                var p = Path()
                let phase: CGFloat = row.isMultiple(of: 2) ? 0 : .pi
                p.move(to: CGPoint(x: 0, y: y + amplitude * sin(phase)))
                var x: CGFloat = 0
                while x <= size.width {
                    x += 2
                    p.addLine(to: CGPoint(x: x, y: y + amplitude * sin(x / period * 2 * .pi + phase)))
                }
                ctx.stroke(p, with: .color(line), lineWidth: 1)
                y += spacing
                row += 1
            }
        }
        .accessibilityHidden(true)
    }
}

/// A small swatch of tint, used to mark meetings hidden from AI.
struct TintChip: View {
    var body: some View {
        TintPattern(line: Color.white.opacity(0.35), ground: .clear, spacing: 3, amplitude: 0.8, period: 6)
            .background(Color.white.opacity(0.14))
            .frame(width: 16, height: 11)
            .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(Color.white.opacity(0.45), lineWidth: 0.75))
            .accessibilityLabel("Hidden from AI")
    }
}

// MARK: - The curtain

/// The Privacy Curtain: the tint rolls down over the workspace (recording continues underneath).
struct PrivacyCurtain: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isRecording: Bool
    let open: () -> Void

    var body: some View {
        ZStack {
            TintPattern()
            VStack(spacing: 14) {
                Image(systemName: "envelope.fill")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(Palette.onCobaltSecondary)
                Text("Curtain drawn")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Palette.onCobalt)
                Text(isRecording ? "Still recording underneath. Nothing here is visible on a shared screen." : "Your notes and transcripts are covered.")
                    .font(.callout)
                    .foregroundStyle(Palette.onCobaltSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                Button("Open Curtain", action: open)
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.selectionOnCobalt)
                    .padding(.top, 4)
            }
            .padding(28)
            .background(Palette.cobalt, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .environment(\.colorScheme, .dark)
        .transition(reduceMotion ? .opacity : .move(edge: .top))
    }
}

// MARK: - Small parts

/// Speaker label: filled for Me, outlined for Them, so identity never rests on colour alone.
struct SpeakerLabel: View {
    let voice: String
    let name: String

    init(speaker: Speaker) {
        voice = speaker.rawValue
        name = speaker.label
    }

    init(voice: String, name: String) {
        self.voice = voice
        self.name = name
    }

    private var speaker: Speaker { Voices.speaker(of: voice) }

    var body: some View {
        let color = Palette.voice(voice)
        Text(name.uppercased())
            .lineLimit(1)
            .font(.system(size: 9.5, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(speaker == .me ? Palette.paper : color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background {
                let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
                if speaker == .me { shape.fill(color) } else { shape.strokeBorder(color, lineWidth: 1) }
            }
            .fixedSize()
    }
}

/// The recording stamp: vermilion outline, elapsed time. Deliberately still, so it doesn't draw eyes on a shared screen.
struct RecordingStamp: View {
    let elapsed: TimeInterval
    var paused = false

    var body: some View {
        HStack(spacing: 6) {
            if paused {
                Image(systemName: "pause.fill").font(.system(size: 8, weight: .bold))
            } else {
                Circle().fill(Palette.vermilion).frame(width: 7, height: 7)
            }
            Text(paused ? "PAUSED" : "REC")
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.8)
            Text(TranscriptFormatter.timestamp(elapsed))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(paused ? Palette.inkSecondary : Palette.vermilion)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
            .strokeBorder((paused ? Palette.inkSecondary : Palette.vermilion).opacity(0.7), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(paused ? "Paused" : "Recording"), \(TranscriptFormatter.timestamp(elapsed))")
    }
}

/// The wordmark in the sidebar header.
struct Wordmark: View {
    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(0.95))
                    .frame(width: 18, height: 13)
                EnvelopeFlap().fill(Palette.cobalt.opacity(0.9)).frame(width: 18, height: 8).offset(y: -2.5)
                Circle().fill(Palette.vermilion).frame(width: 5, height: 5).offset(y: 1.5)
            }
            Text("Minutes")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.onCobalt)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Minutes")
    }
}

struct EnvelopeFlap: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Appearance

enum AppearanceChoice: String, CaseIterable, Identifiable {
    case dark, light, system
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dark: "Dark"
        case .light: "Light"
        case .system: "Match System"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}

/// Applies the user's appearance choice (Dark unless they pick otherwise).
struct AppearanceModifier: ViewModifier {
    @AppStorage(Prefs.appearance) private var appearance = AppearanceChoice.dark.rawValue
    func body(content: Content) -> some View {
        content.preferredColorScheme((AppearanceChoice(rawValue: appearance) ?? .dark).colorScheme)
    }
}
