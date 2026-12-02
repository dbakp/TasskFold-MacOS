import SwiftUI
import AppKit

struct AppearanceSettings: View {
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("accent") private var accent = "rose"
    @AppStorage("mac.taskDensity") private var density = DS.Size.densityDefault
    @AppStorage(DayRingSetting.key) private var showDayRing = true
    @AppStorage("mac.savedAccents") private var saved = ""
    @State private var proposed = Color.accentValue(UserDefaults.standard.string(forKey: "accent") ?? "rose")
    @State private var colorPanel = AccentColorPanel()
    private var customs: [String] { saved.split(separator: ",").map(String.init) }
    var body: some View {
        // A native grouped form with the system tint (owner decision 8): Settings is not where the brand lives.
        Form {
            Section {
                Picker("Appearance", selection: $appearance) { Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark") }.pickerStyle(.segmented)
                Picker("Density", selection: $density) { Text("Compact").tag("compact"); Text("Roomy").tag("roomy") }.pickerStyle(.segmented).accessibilityIdentifier("taskDensity")
                Toggle("Day ring", isOn: $showDayRing).accessibilityIdentifier("showDayRingToggle").help(DayRingSetting.footer)
            }
            Section("Accent") {
                // One row of circles, a ring on the selected one, and its name shown once under the row (as macOS Appearance does).
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        ForEach(Color.accents, id: \.key) { option in swatch(option.key, option.name, option.color) }
                        // A custom colour applies as you pick it, and is kept in the recent colours below.
                        Button {
                            colorPanel.show(proposed) { proposed = $0; applyCustom($0) }
                        } label: {
                            Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                                .frame(width: Self.dot, height: Self.dot)
                                .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
                                .padding(3)
                        }.buttonStyle(.plain).help("Custom…")
                            .accessibilityLabel("Choose custom color").accessibilityIdentifier("customAccentPicker")
                    }
                    Text(selectedName).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("accentName")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                if !customs.isEmpty {
                    LabeledContent("Recent") {
                        ScrollView(.horizontal) {
                            HStack(spacing: 12) {
                                ForEach(customs, id: \.self) { value in
                                    swatch("custom:" + value.dropFirst(), value, Color.project(value))
                                        .contextMenu { Button("Remove Saved Color") { saved = customs.filter { $0 != value }.joined(separator: ",") } }
                                }
                            }
                        }.scrollIndicators(.hidden)
                    }
                }
            }
        }.formStyle(.grouped).onDisappear { colorPanel.close() }
    }
    private func applyCustom(_ color: Color) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
        let value = String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()), Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
        saved = ([value] + customs.filter { $0 != value }).prefix(24).joined(separator: ",")
        accent = "custom:" + value.dropFirst()
    }
    private static let dot: CGFloat = 24
    private var selectedName: String {
        if let known = Color.accents.first(where: { $0.key == accent }) { return known.name }
        return accent.hasPrefix("custom:") ? "Custom" : accent.capitalized
    }
    private func swatch(_ value: String, _ name: String, _ color: Color) -> some View {
        let selected = accent == value
        return Button { accent = value } label: {
            Circle().fill(color).frame(width: Self.dot, height: Self.dot)
                .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
                // The ring sits just outside the dot, so selecting never moves its neighbours.
                .padding(3).overlay(Circle().strokeBorder(Color.primary.opacity(0.85), lineWidth: 2).opacity(selected ? 1 : 0))
        }.buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("accent-" + value)
    }
}

/// An explicit native-panel action is keyboard/VoiceOver accessible, including on macOS versions
/// whose SwiftUI color well does not reliably implement the accessibility press action.
@MainActor private final class AccentColorPanel: NSObject {
    private var changed: ((Color) -> Void)?
    func show(_ color: Color, changed: @escaping (Color) -> Void) {
        self.changed = changed
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = NSColor(color)
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.makeKeyAndOrderFront(nil)
    }
    @objc private func colorChanged(_ sender: NSColorPanel) { changed?(Color(nsColor: sender.color)) }
    func close() {
        guard changed != nil else { return }
        NSColorPanel.shared.close()
        NSColorPanel.shared.setTarget(nil)
        NSColorPanel.shared.setAction(nil)
        changed = nil
    }
}
