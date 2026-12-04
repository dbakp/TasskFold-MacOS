import SwiftUI
import AppKit
import AVFoundation

/// The iOS motion vocabulary tuned for the desktop: the same set of tokens, shorter and with less bounce,
/// because a pointer is more precise than a finger and a large window magnifies overshoot.
enum Motion {
    /// Rows entering, leaving, or moving.
    static let layout = Animation.spring(duration: 0.3, bounce: 0.08)
    /// State flips: checks, chevrons, selection.
    static let quick = Animation.spring(duration: 0.18, bounce: 0.04)
    /// A card lifting off the surface.
    static let lift = Animation.spring(duration: 0.22, bounce: 0.14)
    /// A card settling after a drop.
    static let settle = Animation.spring(duration: 0.32, bounce: 0.1)
    /// Something following the pointer.
    static let track = Animation.interactiveSpring(response: 0.14, dampingFraction: 0.9)

    static func respecting(_ reduceMotion: Bool, _ animation: Animation) -> Animation? {
        reduceMotion ? .easeInOut(duration: 0.12) : animation
    }
}

/// Trackpad feedback only where the Mac convention expects it: an alignment tick as a drag crosses a slot,
/// and a level change when something lands or completes. Nothing fires for plain clicks.
@MainActor
enum Feedback {
    private static var performer: NSHapticFeedbackPerformer { NSHapticFeedbackManager.defaultPerformer }
    /// Insertion point moved to a new slot.
    static func tick() { performer.perform(.alignment, performanceTime: .now) }
    /// A dragged task landed.
    static func drop() { performer.perform(.levelChange, performanceTime: .now) }
    /// A task was completed. The completion that closes the day's ring passes `sound: false`: the ring's own two-note cue plays instead.
    static func complete(sound: Bool = true) { performer.perform(.levelChange, performanceTime: .drawCompleted); if sound { CompletionSound.play() } }
    /// A celebration moment, such as reaching the daily goal.
    static func celebrate() { performer.perform(.levelChange, performanceTime: .now) }
}

/// The soft completion "pling" bundled with the app. Preference: Settings > General > Play sound on completion.
@MainActor
enum CompletionSound {
    static let defaultsKey = "playCompletionSound"
    private static var player: AVAudioPlayer? = {
        guard let url = Bundle.main.url(forResource: "complete", withExtension: "wav") else { return nil }
        let player = try? AVAudioPlayer(contentsOf: url)
        player?.volume = 0.5
        player?.prepareToPlay()
        return player
    }()
    static var enabled: Bool { UserDefaults.standard.object(forKey: defaultsKey) == nil ? true : UserDefaults.standard.bool(forKey: defaultsKey) }
    static func play() {
        guard enabled, let player else { return }
        player.currentTime = 0
        player.play()
    }
    /// The two-note cue for the ring closing (Phase 11.15): the same pluck, a fifth apart, 380 ms. Same setting; the caller plays it once a day.
    private static var ringPlayer: AVAudioPlayer? = {
        guard let url = Bundle.main.url(forResource: "complete-ring", withExtension: "wav") else { return nil }
        let player = try? AVAudioPlayer(contentsOf: url)
        player?.volume = 0.5
        player?.prepareToPlay()
        return player
    }()
    /// How many times the ring cue was asked to sound this launch (read by the UI tests).
    private(set) static var ringPlays = 0
    static func playRing() {
        guard enabled else { return }
        ringPlays += 1
        guard let ringPlayer else { return }
        ringPlayer.currentTime = 0
        ringPlayer.play()
    }
}

/// Gentle scale-and-dim press feedback for clickable surfaces that are not system buttons.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.985
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(Motion.quick, value: configuration.isPressed)
    }
}

/// Springy icon button: the check control and other single-glyph controls.
struct GlyphStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(Motion.quick, value: configuration.isPressed)
            .contentShape(.rect)
    }
}

extension View {
    /// Applies a shared animation only when Reduce Motion is off.
    func motion<V: Equatable>(_ animation: Animation, value: V, reduceMotion: Bool) -> some View {
        self.animation(Motion.respecting(reduceMotion, animation), value: value)
    }
}

/// The surface behind a task card in the calendar and drag previews. Continuous corners, hairline edge.
struct CardSurface: ViewModifier {
    var radius: CGFloat = 10
    var elevated = false
    func body(content: Content) -> some View {
        content
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(elevated ? 0.4 : 0.7), lineWidth: 1))
            .shadow(color: .black.opacity(elevated ? 0.22 : 0.04), radius: elevated ? 18 : 1.5, y: elevated ? 10 : 1)
    }
}

/// A subtle hover wash for rows that are not inside a system List.
struct HoverHighlight: ViewModifier {
    @State private var hovering = false
    var radius: CGFloat = 8
    func body(content: Content) -> some View {
        content
            .background(Color.primary.opacity(hovering ? 0.05 : 0), in: .rect(cornerRadius: radius, style: .continuous))
            .onHover { hovering = $0 }
            .animation(Motion.quick, value: hovering)
    }
}

extension Color {
    /// The accent chosen in Settings ▸ Appearance (a local preference using iOS-compatible values). Read live so a change repaints.
    static var taskfold: Color {
        let key = UserDefaults.standard.string(forKey: "accent") ?? "rose"
        // "rose" keeps its stored key; it is now the brand crimson (#C8102E light, #FF4F6B dark), which already reads at 4.5:1.
        return key == "rose" ? Color(brand: Brand.crimson) : adaptiveAccent(key)
    }
    static func accentValue(_ value: String) -> Color {
        let hex = value.replacingOccurrences(of: "custom:", with: "").replacingOccurrences(of: "#", with: "")
        if hex.count == 6, let n = UInt64(hex, radix: 16) { return Color(red: Double((n >> 16) & 255)/255, green: Double((n >> 8) & 255)/255, blue: Double(n & 255)/255) }
        return accents.first { $0.key == value }?.color ?? accents[0].color
    }
    /// Preserve the saved hue while making accent text/controls readable on native surfaces.
    static func adaptiveAccent(_ value: String) -> Color {
        let base = NSColor(accentValue(value)).usingColorSpace(.sRGB) ?? .systemPink
        let components = [base.redComponent, base.greenComponent, base.blueComponent]
        return Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let background = dark ? CGFloat(0.20) : CGFloat(0.92)
            let backgroundLuminance = luminance([background, background, background])
            var rgb = components
            for step in 0...100 {
                let amount = CGFloat(step) / 100
                rgb = components.map { dark ? $0 + (1 - $0) * amount : $0 * (1 - amount) }
                let light = luminance(rgb)
                if (max(light, backgroundLuminance) + 0.05) / (min(light, backgroundLuminance) + 0.05) >= 4.5 { break }
            }
            return NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        })
    }
    private static func luminance(_ rgb: [CGFloat]) -> Double {
        func linear(_ x: CGFloat) -> Double { let x = Double(x); return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb[0]) + 0.7152 * linear(rgb[1]) + 0.0722 * linear(rgb[2])
    }
    static var onAccent: Color { contrastingForeground(on: taskfold) }
    static func contrastingForeground(on background: Color) -> Color {
        let native = NSColor(background)
        return Color(nsColor: NSColor(name: nil) { appearance in
            var resolved = NSColor.black
            appearance.performAsCurrentDrawingAppearance { resolved = native.usingColorSpace(.sRGB) ?? .black }
            return luminance([resolved.redComponent, resolved.greenComponent, resolved.blueComponent]) > 0.179 ? .black : .white
        })
    }
    static let accents: [(key: String, name: String, color: Color)] = [
        ("rose", "Crimson", Color(red: 0.784, green: 0.063, blue: 0.180)),
        ("coral", "Coral", Color(red: 0.96, green: 0.36, blue: 0.30)),
        ("amber", "Amber", Color(red: 0.95, green: 0.60, blue: 0.10)),
        ("moss", "Moss", Color(red: 0.24, green: 0.62, blue: 0.40)),
        ("teal", "Teal", Color(red: 0.10, green: 0.60, blue: 0.62)),
        ("sky", "Sky", Color(red: 0.16, green: 0.50, blue: 0.92)),
        ("indigo", "Indigo", Color(red: 0.36, green: 0.36, blue: 0.86)),
        ("plum", "Plum", Color(red: 0.62, green: 0.30, blue: 0.72)),
    ]
    /// Priority as a colour, for flags and pickers. In task rows priority is the strength of the check (`CheckStrength`).
    static func priority(_ value: Int) -> Color {
        switch value {
        case 1: Color(brand: Brand.crimson)
        case 2: Color(brand: Brand.crimson, opacity: 0.6, darkOpacity: 0.6)
        case 3: Color(brand: Brand.ink, opacity: 0.55, darkOpacity: 0.6)
        default: Color(brand: Brand.secondary)
        }
    }
    /// A stored project colour drawn as its nearest identity-palette hue. Stored values are never rewritten.
    /// Prefer `DS.Palette.project(record)`, which also gives colourless projects a stable hue from their id.
    static func project(_ value: String) -> Color {
        ProjectPalette.rgb(stored: value).map { ProjectPalette.nearest($0).color } ?? ProjectPalette.inbox.color
    }
}

/// A drawn check control following the transitions.dev checkbox and success-check recipes: the ring carries the
/// priority colour, the fill lands in 150 ms, and the check path draws over 350 ms with smooth-out easing. When
/// a task is completed the glyph also settles in from a slight rotation and blur so the moment reads as a success.
struct CheckMark: View {
    var checked: Bool
    var color: Color
    var emphasized: Bool
    var size: CGFloat = 18
    /// Overrides the ring colour (used for the quiet P4 ring); the checked fill still follows `color`.
    var stroke: Color? = nil
    /// Opacity of the tint inside the ring while open (priority 1-3 rows use 0.1).
    var restFill: Double = 0
    /// Faint tick shown while hovering the control.
    var previewCheck = false
    /// When set, the open ring is drawn as the priority's check strength (P1 2.5pt crimson with a 15% fill down to a
    /// P4 hairline) and the done fill is `doneColor` (the project colour). `color`/`emphasized` then only tint the glyphs.
    var priority: Int? = nil
    var doneColor: Color? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var fill: Color { doneColor ?? (emphasized ? color : Color.taskfold) }
    var body: some View {
        ZStack {
            if let priority {
                PriorityCheck(priority: priority, checked: false, size: size).opacity(checked ? 0 : 1)
                    .animation(Transitions.Ease.smoothOut(Transitions.Duration.quick), value: checked)
            } else {
            Circle().fill((stroke ?? color).opacity(checked ? 0 : restFill))
            Circle().strokeBorder((stroke ?? color).opacity(stroke != nil || emphasized ? 0.9 : 0.55), lineWidth: emphasized ? 1.6 : 1.3)
                .opacity(checked ? 0 : 1)
                .animation(Transitions.Ease.smoothOut(Transitions.Duration.quick), value: checked)
            }
            Circle().fill(checked ? fill : .clear)
                .scaleEffect(checked ? 1 : 0.6)
                .animation(Transitions.Ease.smoothOut(Transitions.Duration.quick), value: checked)
            DrawnCheck()
                .stroke((stroke ?? color).opacity(0.5), style: StrokeStyle(lineWidth: max(1.6, size * 0.11), lineCap: .round, lineJoin: .round))
                .opacity(previewCheck && !checked ? 1 : 0)
                .animation(Transitions.Ease.smoothOut(Transitions.Duration.quick), value: previewCheck)
            DrawnCheck()
                .trim(from: 0, to: checked ? 1 : 0)
                .stroke(doneColor != nil ? Color.white : Color.contrastingForeground(on: emphasized ? color : .taskfold), style: StrokeStyle(lineWidth: max(1.6, size * 0.11), lineCap: .round, lineJoin: .round))
                .rotationEffect(.degrees(checked || reduceMotion ? 0 : 80))
                .blur(radius: checked || reduceMotion ? 0 : Transitions.Blur.large * 0.4)
                .opacity(checked ? 1 : 0)
                .animation(checked ? Transitions.Ease.smoothOut(Transitions.Duration.medium).delay(reduceMotion ? 0 : Transitions.Duration.micro) : Transitions.Ease.smoothOut(Transitions.Duration.quick), value: checked)
        }
        .frame(width: size, height: size)
    }
}

struct TaskfoldMark: View {
    var size: CGFloat = 72
    var body: some View {
        Image(systemName: "checkmark.rectangle.stack.fill")
            .font(.system(size: size * 0.46, weight: .medium)).symbolRenderingMode(.hierarchical)
            .foregroundStyle(Color.taskfold).frame(width: size, height: size)
            .background(Color.taskfold.opacity(0.1), in: .rect(cornerRadius: size * 0.28, style: .continuous))
    }
}

/// Metadata must retain its value when text grows or the task column narrows.
struct WrappingMetadataLabelStyle: LabelStyle {
    var wraps: Bool
    func makeBody(configuration: Configuration) -> some View {
        if wraps {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                configuration.icon.accessibilityHidden(true)
                configuration.title.lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.accessibilityElement(children: .combine)
        } else {
            Label(configuration).labelStyle(.titleAndIcon)
        }
    }
}

/// A soft accent tint on a row another device or a collaborator just changed. It appears at once and fades out
/// over about 1.5 s. Opacity only, so Reduce Motion needs no alternative. Never used for this device's own edits.
struct RemoteChangeHighlight: ViewModifier {
    @Environment(Store.self) private var store
    let id: String
    func body(content: Content) -> some View {
        let active = store.remoteHighlightIDs.contains(id)
        content.background {
            Rectangle().fill(Color.taskfold.opacity(active ? 0.10 : 0))
                .animation(active ? .easeOut(duration: 0.12) : .easeOut(duration: SyncTiming.remoteHighlightFade), value: active)
                .allowsHitTesting(false)
        }
    }
}
extension View {
    func remoteChangeHighlight(_ id: String) -> some View { modifier(RemoteChangeHighlight(id: id)) }
}
