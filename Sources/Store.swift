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

    var current: Earbuds? {
        buds.first { $0.device.addressString == selectedAddress } ?? buds.first
    }

    override init() {
        super.init()
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(deviceConnected(_:device:)))
        scan()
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

    private func consider(_ d: IOBluetoothDevice) {
        guard let addr = d.addressString, !buds.contains(where: { $0.device.addressString == addr }) else { return }
        if Earbuds.isCompatible(d) {
            let b = Earbuds(device: d)
            buds.append(b)
            buds.sort { $0.name < $1.name }
            d.register(forDisconnectNotification: self, selector: #selector(deviceDisconnected(_:device:)))
            b.refresh()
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.consider(device) }
    }

    @objc private func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        note.unregister()
        buds.removeAll { b in
            guard b.device.addressString == device.addressString else { return false }
            b.link.close()
            return true
        }
    }
}
