import SwiftUI
import AppKit
import ServiceManagement

@main
struct BoatBarApp: App {
    @StateObject private var store = Store.shared

    init() {
        HotKey.shared.action = { Store.shared.cycleNoiseOnCurrent() }
        HotKey.shared.setEnabled(UserDefaults.standard.bool(forKey: Prefs.noiseHotKey))
        _ = BatteryAlerts.shared   // becomes the notification delegate

        // `--preview`: also show the panel in a normal window (handy for screenshots and troubleshooting).
        guard CommandLine.arguments.contains("--preview") else { return }
        DispatchQueue.main.async {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.title = "BoatBar"
            w.contentView = NSHostingView(rootView: PanelView().environmentObject(Store.shared)
                .background(VisualEffect()))
            w.center()
            w.makeKeyAndOrderFront(nil)
            PreviewWindow.window = w
            // `--preview <file.png>`: also save an image of the panel once the earbuds have answered.
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--preview"), i + 1 < args.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
                }
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(store)
        } label: {
            MenuLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Menu bar label

struct MenuLabel: View {
    @ObservedObject var store: Store
    @AppStorage(Prefs.menuBattery) private var showBattery = false
    var body: some View {
        if showBattery, let b = store.current { BatteryLabel(buds: b) }
        else { Image(systemName: "earbuds") }
    }
}

struct BatteryLabel: View {
    @ObservedObject var buds: Earbuds
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "earbuds")
            if let p = buds.lowestBattery { Text("\(p)%").monospacedDigit() }
        }
    }
}

// MARK: - Panel

struct PanelView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let b = store.current {
                if store.buds.count > 1 { DevicePicker() }
                BudsPanel(buds: b)
            } else {
                EmptyState()
            }
            Divider().padding(.vertical, 6)
            Footer()
        }
        .padding(12)
        .frame(width: 300)
        .onAppear { store.panelOpened() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.panelOpened()
        }
    }
}

struct DevicePicker: View {
    @EnvironmentObject var store: Store
    var body: some View {
        HStack(spacing: 6) {
            ForEach(store.buds, id: \.device.addressString) { b in
                let on = b === store.current
                Button { store.select(b) } label: {
                    Text(b.name).font(.caption.weight(.medium)).lineLimit(1)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(on ? Color.accentColor : Color.primary.opacity(0.08)))
                        .foregroundStyle(on ? .white : .primary)
                }.buttonStyle(.plain)
            }
        }
        .padding(.bottom, 10)
    }
}

struct BudsPanel: View {
    @ObservedObject var buds: Earbuds

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Header(buds: buds)

            if let noise = buds.noise {
                SectionTitle("Noise Control")
                NoiseControl(buds: buds, mode: noise)
            }

            if let eq = buds.eqIndex {
                SectionTitle("Equalizer")
                Segmented(options: [(UInt8(1), "boAt Signature"), (UInt8(2), "Custom")], selection: eq) { buds.setEQ($0) }
            }

            let toggles = Earbuds.Toggle.allCases.filter { buds.toggles[$0] != nil }
            if !toggles.isEmpty || buds.spatial != nil || buds.gameMode != nil {
                SectionTitle("Features")
                VStack(spacing: 2) {
                    ForEach(toggles, id: \.self) { t in
                        FeatureRow(icon: t.icon, title: t.title, isOn: buds.toggles[t] == true,
                                   enabled: t != .inEarTone || buds.toggles[.inEarDetection] != false) { buds.set(t, $0) }
                    }
                    if let g = buds.gameMode {
                        FeatureRow(icon: "gamecontroller", title: "Game Mode (Low Latency)", isOn: g) { buds.setGameMode($0) }
                    }
                    if let s = buds.spatial {
                        FeatureRow(icon: "dot.radiowaves.left.and.right", title: "Spatial Audio", isOn: s) { buds.setSpatial($0) }
                    }
                }
            }
        }
    }
}

// MARK: - Header

struct Header: View {
    @ObservedObject var buds: Earbuds
    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(LinearGradient(colors: [.accentColor.opacity(0.9), .accentColor.opacity(0.6)],
                                             startPoint: .top, endPoint: .bottom))
                Image(systemName: "earbuds").font(.system(size: 19, weight: .medium)).foregroundStyle(.white)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text(buds.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Circle().fill(buds.linkOpen ? Color.green : Color.orange).frame(width: 6, height: 6)
                    Text(buds.linkOpen ? "Connected" : "Connecting…").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let pct = buds.lowestBattery { BatteryGauge(percent: pct) }
        }
        .padding(.bottom, 4)
        if let mine = buds.battery, let other = buds.partnerBattery {
            HStack(spacing: 14) {
                BudBattery(title: "Connected bud", percent: mine)
                BudBattery(title: "Other bud", percent: other)
            }
            .padding(.top, 2)
        }
    }
}

/// One earbud's charge, shown under the header when both earbuds answer.
struct BudBattery: View {
    let title: String, percent: Int
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "earbuds").font(.system(size: 10))
            Text(title)
            Text("\(percent)%").monospacedDigit().foregroundStyle(percent <= 20 ? Color.red : Color.primary)
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
    }
}

struct BatteryGauge: View {
    let percent: Int
    var color: Color { percent <= 20 ? .red : percent <= 40 ? .orange : .green }
    var body: some View {
        HStack(spacing: 5) {
            Text("\(percent)%").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3.5).stroke(Color.primary.opacity(0.35), lineWidth: 1)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .frame(width: max(2, 20 * CGFloat(percent) / 100))
                        .padding(2)
                }
                .frame(width: 25, height: 12)
                RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.35)).frame(width: 1.5, height: 4)
            }
        }
        .help("Battery \(percent)%")
    }
}

// MARK: - Noise control

struct NoiseControl: View {
    @ObservedObject var buds: Earbuds
    let mode: Earbuds.NoiseMode

    private var isANC: Bool { if case .anc = mode { return true }; return false }
    private var isAmbient: Bool { if case .ambient = mode { return true }; return false }
    private var ancLevel: UInt8 { if case .anc(let l) = mode { return l }; return buds.lastANCLevel }
    private var ambientLevel: UInt8 { if case .ambient(let l) = mode { return l }; return buds.lastAmbientLevel }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                RoundToggle(icon: "ear", title: "Off", on: mode == .off) { buds.setNoise(.off) }
                RoundToggle(icon: "person.wave.2.fill", title: "Ambient", on: isAmbient) { buds.setNoise(.ambient(ambientLevel)) }
                RoundToggle(icon: "waveform.badge.minus", title: "Noise\nCancellation", on: isANC) { buds.setNoise(.anc(ancLevel)) }
            }
            if isANC {
                Segmented(options: [(UInt8(1), "Mild"), (UInt8(2), "Moderate"), (UInt8(3), "Max")], selection: ancLevel) {
                    buds.setNoise(.anc($0))
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if isAmbient {
                Segmented(options: Earbuds.NoiseMode.ambientLevels, selection: ambientLevel) {
                    buds.setNoise(.ambient($0))
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: isANC)
        .animation(.easeInOut(duration: 0.18), value: isAmbient)
    }
}

struct RoundToggle: View {
    let icon: String, title: String, on: Bool, action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(on ? Color.accentColor : Color.primary.opacity(hover ? 0.16 : 0.09))
                    Image(systemName: icon).font(.system(size: 17, weight: .medium))
                        .foregroundStyle(on ? Color.white : Color.primary)
                }
                .frame(width: 46, height: 46)
                .shadow(color: on ? Color.accentColor.opacity(0.35) : .clear, radius: 5, y: 2)
                Text(title).font(.system(size: 10.5, weight: on ? .semibold : .regular))
                    .multilineTextAlignment(.center).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(on ? .primary : .secondary)
                    .frame(height: 26, alignment: .top)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeInOut(duration: 0.15), value: on)
    }
}

// MARK: - Shared controls

struct Segmented<T: Equatable>: View {
    let options: [(T, String)]
    let selection: T
    let onPick: (T) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let (value, label) = options[i]
                let on = value == selection
                Button { onPick(value) } label: {
                    Text(label).font(.system(size: 11.5, weight: on ? .semibold : .regular))
                        .frame(maxWidth: .infinity).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.primary.opacity(0.14) : .clear))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .animation(.easeInOut(duration: 0.15), value: selection)
    }
}

struct SectionTitle: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.top, 14).padding(.bottom, 7)
    }
}

struct FeatureRow: View {
    let icon: String, title: String, isOn: Bool
    var enabled = true
    let set: (Bool) -> Void
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
                Image(systemName: icon).font(.system(size: 12, weight: .medium))
            }
            .frame(width: 24, height: 24)
            Text(title).font(.system(size: 13))
            Spacer()
            Toggle("", isOn: Binding(get: { isOn }, set: set))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .padding(.vertical, 3)
        .opacity(enabled ? 1 : 0.45)
        .disabled(!enabled)
    }
}

extension Earbuds.NoiseMode {
    /// Passthrough filters 5–7, weakest to strongest. The boAt app's own "Ambient" shortcut uses 6.
    static let ambientLevels: [(UInt8, String)] = [(5, "Low"), (6, "Medium"), (7, "High")]

    var title: String {
        switch self {
        case .off: return "Off"
        case .ambient(let l):
            return Self.ambientLevels.first { $0.0 == l }.map { "Ambient · \($0.1)" } ?? "Ambient"
        case .anc(let l):
            switch l { case 1: return "ANC · Mild"; case 2: return "ANC · Moderate"; case 3: return "ANC · Max"; default: return "Noise Cancellation" }
        case .other: return "Device Mode"
        }
    }
    var icon: String {
        switch self {
        case .off, .other: return "ear"
        case .ambient: return "person.wave.2.fill"
        case .anc: return "waveform.badge.minus"
        }
    }
}

extension Earbuds.Toggle {
    var icon: String {
        switch self {
        case .inEarDetection: return "ear.badge.checkmark"
        case .inEarTone: return "bell.badge"
        case .multipoint: return "laptopcomputer.and.iphone"
        case .speakThru: return "bubble.left.and.text.bubble.right"
        }
    }
}

// MARK: - Empty state & footer

struct EmptyState: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "earbuds").font(.system(size: 30)).foregroundStyle(.secondary)
            Text("No earbuds connected").font(.headline)
            Text("Connect your boAt earbuds in Bluetooth settings.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 18)
    }
}

struct Footer: View {
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    var body: some View {
        VStack(spacing: 0) {
            SettingsSection()
            MenuRow(title: "Bluetooth Settings…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
            }
            HStack {
                Text("Launch at Login").font(.system(size: 13))
                Spacer()
                Toggle("", isOn: Binding(get: { launchAtLogin }, set: { on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { NSSound.beep() }
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                })).toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            MenuRow(title: "Quit BoatBar", shortcut: "⌘Q") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}

struct SettingsSection: View {
    @State private var expanded = false
    @AppStorage(Prefs.menuBattery) private var menuBattery = false
    @AppStorage(Prefs.lowBatteryAlerts) private var lowBattery = false
    @AppStorage(Prefs.noiseHotKey) private var hotKey = false
    @AppStorage(Prefs.connectMode) private var connectMode = Prefs.ConnectMode.keep.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack {
                    Text("Settings").font(.system(size: 13))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary).rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 2) {
                    FeatureRow(icon: "battery.75", title: "Battery in Menu Bar", isOn: menuBattery) { menuBattery = $0 }
                    FeatureRow(icon: "bell", title: "Low Battery Alerts", isOn: lowBattery) { on in
                        guard on else { lowBattery = false; return }
                        BatteryAlerts.requestPermission { ok in lowBattery = ok; if !ok { NSSound.beep() } }
                    }
                    FeatureRow(icon: "keyboard", title: "Noise Shortcut \(HotKey.display)", isOn: hotKey) { on in
                        hotKey = on
                        HotKey.shared.setEnabled(on)
                    }
                    Text("Noise control when earbuds connect").font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.top, 6).padding(.bottom, 4)
                    Segmented(options: Prefs.ConnectMode.allCases.map { ($0.rawValue, $0.title) },
                              selection: connectMode) { connectMode = $0 }
                }
                .padding(.horizontal, 6).padding(.bottom, 6)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: expanded)
    }
}

struct MenuRow: View {
    let title: String
    var shortcut: String? = nil
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 13))
                Spacer()
                if let s = shortcut { Text(s).font(.system(size: 12)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(hover ? Color.primary.opacity(0.1) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

enum PreviewWindow { static var window: NSWindow? }

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView(); v.material = material; v.blendingMode = .behindWindow; v.state = .active; return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
