import AppKit
import Carbon
import SwiftUI
import UserNotifications

/// UserDefaults keys for the panel's Settings section.
enum Prefs {
    static let menuBattery = "menuBarBattery"          // Bool: show battery % next to the menu bar icon
    static let lowBatteryAlerts = "lowBatteryAlerts"   // Bool: notify at 20 % and 10 %
    static let noiseHotKey = "noiseHotKey"             // Bool: ⌃⌥N cycles noise control
    static let connectMode = "connectMode"             // String: ConnectMode raw value

    enum ConnectMode: String, CaseIterable {
        case keep, anc, ambient, off
        var title: String {
            switch self {
            case .keep: return "Keep"
            case .anc: return "ANC"
            case .ambient: return "Ambient"
            case .off: return "Off"
            }
        }
    }

    static var connect: ConnectMode {
        ConnectMode(rawValue: UserDefaults.standard.string(forKey: connectMode) ?? "") ?? .keep
    }
}

// MARK: - Global hotkey

/// One system-wide shortcut (⌃⌥N) registered through Carbon, which needs no Accessibility permission.
final class HotKey {
    static let shared = HotKey()
    static let display = "⌃⌥N"
    var action: (() -> Void)?

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func setEnabled(_ on: Bool) {
        if on, ref == nil {
            if handler == nil {
                var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
                InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                    DispatchQueue.main.async { HotKey.shared.action?() }
                    return noErr
                }, 1, &spec, nil, &handler)
            }
            let id = EventHotKeyID(signature: OSType(0x4242_4152), id: 1)   // 'BBAR'
            RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey), id,
                                GetApplicationEventTarget(), 0, &ref)
        } else if !on, let r = ref {
            UnregisterEventHotKey(r)
            ref = nil
        }
    }
}

// MARK: - On-screen popup

/// A small translucent popup near the bottom of the screen, like the system volume HUD.
enum HUD {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(icon: String, text: String) {
        let view = VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 30, weight: .medium))
            Text(text).font(.system(size: 13, weight: .semibold))
        }
        .frame(width: 160, height: 110)
        .background(VisualEffect(material: .hudWindow))
        .clipShape(RoundedRectangle(cornerRadius: 18))

        let p = panel ?? {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 110),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .statusBar
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel = p
            return p
        }()
        p.contentView = NSHostingView(rootView: view)
        if let s = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: s.midX - 80, y: s.minY + s.height * 0.18))
        }
        p.alphaValue = 1
        p.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; p.animator().alphaValue = 0 },
                                                 completionHandler: { p.orderOut(nil) })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}

// MARK: - Low battery notifications

final class BatteryAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = BatteryAlerts()
    private let thresholds = [20, 10]
    private var notified: [String: Int] = [:]   // device address → lowest threshold already announced

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    static func requestPermission(_ done: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            DispatchQueue.main.async { done(ok) }
        }
    }

    func update(address: String, name: String, percent: Int) {
        if percent > thresholds[0] + 5 { notified[address] = nil; return }   // charged back up: re-arm
        guard UserDefaults.standard.bool(forKey: Prefs.lowBatteryAlerts) else { return }
        let already = notified[address] ?? Int.max
        guard let t = thresholds.filter({ percent <= $0 && $0 < already }).min() else { return }
        notified[address] = t

        let c = UNMutableNotificationContent()
        c.title = "\(name) battery low"
        c.body = "\(percent)% remaining."
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "battery-\(address)", content: c, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}
