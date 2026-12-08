import Foundation
import Combine
import IOBluetooth

/// Tracks connected compatible earbuds and which one the panel shows.
final class Store: NSObject, ObservableObject {
    static let shared = Store()
    @Published private(set) var buds: [Earbuds] = []
    @Published var selectedAddress: String?

    private var connectNote: IOBluetoothUserNotification?
    private var sdpPending = Set<String>()
    private var batterySubs: [String: AnyCancellable] = [:]
    private var pollTimer: Timer?

    var current: Earbuds? {
        buds.first { $0.device.addressString == selectedAddress } ?? buds.first
    }

    override init() {
        super.init()
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(deviceConnected(_:device:)))
        scan()
        // Keep the battery fresh for the menu bar and low-battery alerts. Only uses links that are already open,
        // so it never takes the control channel back from a phone.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            let d = UserDefaults.standard
            guard d.bool(forKey: Prefs.menuBattery) || d.bool(forKey: Prefs.lowBatteryAlerts) else { return }
            self?.buds.filter(\.linkOpen).forEach { $0.refreshBattery() }
        }
    }

    /// Cycles noise control on the earbuds shown in the panel and flashes the new mode on screen.
    func cycleNoiseOnCurrent() {
        guard let b = current else { HUD.show(icon: "earbuds", text: "No earbuds"); return }
        guard let mode = b.cycleNoise() else {
            // Not read yet (link just opened): read it, then try once more.
            b.refreshNoise()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if let m = b.cycleNoise() { HUD.show(icon: m.icon, text: m.title) }
                else { HUD.show(icon: "earbuds", text: "Not available") }
            }
            return
        }
        HUD.show(icon: mode.icon, text: mode.title)
    }

    func scan() {
        for case let d as IOBluetoothDevice in IOBluetoothDevice.pairedDevices() ?? [] where d.isConnected() {
            consider(d)
        }
    }

    func panelOpened() {
        scan()
        current?.refresh()
    }

    func select(_ b: Earbuds) {
        selectedAddress = b.device.addressString
        b.refresh()
    }

    private func consider(_ d: IOBluetoothDevice, justConnected: Bool = false) {
        guard let addr = d.addressString, !buds.contains(where: { $0.device.addressString == addr }) else { return }
        if Earbuds.isCompatible(d) {
            let b = Earbuds(device: d)
            buds.append(b)
            buds.sort { $0.name < $1.name }
            d.register(forDisconnectNotification: self, selector: #selector(deviceDisconnected(_:device:)))
            batterySubs[addr] = b.$battery.combineLatest(b.$partnerBattery)
                .compactMap { [$0, $1].compactMap { $0 }.min() }.removeDuplicates().sink { [weak b] pct in
                guard let b else { return }
                BatteryAlerts.shared.update(address: addr, name: b.name, percent: pct)
            }
            b.refresh()
            if justConnected { applyConnectMode(b) }
        } else if (d.services ?? []).isEmpty, !sdpPending.contains(addr) {
            sdpPending.insert(addr)
            d.performSDPQuery(self)            // services not cached yet: ask, then look again
        }
    }

    @objc func sdpQueryComplete(_ d: IOBluetoothDevice, status: IOReturn) {
        if let a = d.addressString { sdpPending.remove(a) }
        if d.isConnected() { consider(d) }
    }

    @objc private func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        // Let the earbuds finish setting up audio before opening the control channel.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.consider(device, justConnected: true) }
    }

    private func applyConnectMode(_ b: Earbuds) {
        let mode: Earbuds.NoiseMode
        switch Prefs.connect {
        case .keep: return
        case .anc: mode = .anc(b.lastANCLevel)
        case .ambient: mode = .ambient(b.lastAmbientLevel)
        case .off: mode = .off
        }
        b.setNoise(mode)
    }

    @objc private func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        note.unregister()
        if let a = device.addressString { batterySubs[a] = nil }
        buds.removeAll { b in
            guard b.device.addressString == device.addressString else { return false }
            b.link.close()
            return true
        }
    }
}
