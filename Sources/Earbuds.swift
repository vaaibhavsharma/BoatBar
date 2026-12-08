import Foundation
import Combine
import IOBluetooth

/// High-level controls for one pair of Airoha-based boAt earbuds.
/// Every feature is probed on refresh; anything the earbuds don't answer stays `nil` and is hidden in the menu.
final class Earbuds: ObservableObject {
    enum NoiseMode: Equatable {
        case off, anc(UInt8), ambient(UInt8), other(UInt8)
        init(filter: UInt8) {
            switch filter {
            case 0: self = .off
            case 1...4: self = .anc(filter)
            case 5...7: self = .ambient(filter)
            default: self = .other(filter)
            }
        }
    }

    /// boAt feature toggles (command 0x0320 / 0x0321), as named in the boAt Hearables app.
    enum Toggle: UInt8, CaseIterable {
        case inEarDetection = 0x00, multipoint = 0x01, speakThru = 0x03, inEarTone = 0x06
        var title: String {
            switch self {
            case .inEarDetection: return "In-Ear Detection"
            case .inEarTone: return "In-Ear Detection Tone"
            case .multipoint: return "Multipoint (Dual Pairing)"
            case .speakThru: return "Speak-Thru"
            }
        }
    }

    let device: IOBluetoothDevice
    let link: RaceLink
    var name: String { device.name ?? "Earbuds" }

    @Published private(set) var battery: Int?
    @Published private(set) var noise: NoiseMode?
    @Published private(set) var eqIndex: UInt8?
    @Published private(set) var toggles: [Toggle: Bool] = [:]
    @Published private(set) var spatial: Bool?

    @Published private(set) var linkOpen = false

    /// ANC level to return to when cycling back into noise cancellation.
    private(set) var lastANCLevel: UInt8 = 3

    init(device: IOBluetoothDevice) {
        self.device = device
        link = RaceLink(device: device)
        link.onClose = { [weak self] in self?.linkOpen = false }
        link.onOpen = { [weak self] in self?.linkOpen = true }
        link.onIndication = { [weak self] pkt in
            // Battery changes, or a mode switched from the earbud's touch controls.
            if pkt.id == Race.battery { self?.parseBattery(pkt) }
            else if pkt.id == Race.mmiGet || pkt.id == Race.anc { self?.refreshNoise() }
        }
    }

    static func isCompatible(_ d: IOBluetoothDevice) -> Bool { RaceLink.raceChannel(of: d) != nil }

    // MARK: reads

    func refresh() {
        refreshBattery()
        refreshNoise()
        link.request(Race.mmiGet, [0x00, 0x00], match: Earbuds.mmi(0)) { [weak self] p in
            guard let self, let p, p.payload.count >= 4, p.payload[2] == 0 else { return }
            self.eqIndex = p.payload[3]
        }
        for t in Toggle.allCases {
            link.request(Race.boatGet, [t.rawValue], match: Earbuds.boat(Race.boatGet, t.rawValue)) { [weak self] p in
                guard let self, let p, p.payload.count >= 2 else { return }
                self.toggles[t] = p.payload[1] != 0
            }
        }
        link.request(Race.boatGet2, [0x08], match: Earbuds.boat(Race.boatGet2, 0x08)) { [weak self] p in
            guard let self, let p, p.payload.count >= 2 else { return }
            self.spatial = p.payload[1] != 0
        }
    }

    func refreshBattery() {
        link.request(Race.battery, [0x00], match: { $0.type == Race.indication && $0.id == Race.battery }) { [weak self] p in
            if let p { self?.parseBattery(p) }
        }
    }

    private func parseBattery(_ p: RacePacket) {
        guard p.payload.count >= 3, p.payload[0] == 0, p.payload[2] <= 100 else { return }
        battery = Int(p.payload[2])
    }

    func refreshNoise() {
        link.request(Race.mmiGet, [0x05, 0x00], match: Earbuds.mmi(5)) { [weak self] p in
            guard let self, let p, p.payload.count >= 4, p.payload[2] == 0 else { return }
            self.noise = NoiseMode(filter: p.payload[3])
            if case .anc(let l) = self.noise, (1...3).contains(l) { self.lastANCLevel = l }
        }
    }

    private static func mmi(_ module: UInt8) -> (RacePacket) -> Bool {
        { $0.type == Race.resp && $0.id == Race.mmiGet && $0.payload.count >= 2 && $0.payload[0] == module && $0.payload[1] == 0 }
    }
    private static func boat(_ id: UInt16, _ feature: UInt8) -> (RacePacket) -> Bool {
        { $0.type == Race.resp && $0.id == id && $0.payload.first == feature }
    }

    // MARK: writes

    func setNoise(_ mode: NoiseMode) {
        switch mode {
        case .off: link.request(Race.anc, [0x00, 0x0B])
        case .anc(let f), .ambient(let f), .other(let f): link.request(Race.anc, [0x00, 0x0A, f, 0x01])
        }
        noise = mode
        if case .anc(let l) = mode, (1...3).contains(l) { lastANCLevel = l }
        refreshNoise()
    }

    /// ANC → Ambient → Off → ANC. Returns the new mode, or nil if these earbuds have no noise control.
    @discardableResult
    func cycleNoise() -> NoiseMode? {
        guard let cur = noise else { return nil }
        let next: NoiseMode
        switch cur {
        case .anc: next = .ambient(6)
        case .ambient: next = .off
        case .off, .other: next = .anc(lastANCLevel)
        }
        setNoise(next)
        return next
    }

    func setEQ(_ index: UInt8) {
        link.request(Race.peqSetIndex, [0x00, 0x00, index])
        eqIndex = index
    }

    func set(_ t: Toggle, _ on: Bool) {
        link.request(Race.boatSet, [t.rawValue, on ? 1 : 0])
        toggles[t] = on
        link.request(Race.boatGet, [t.rawValue], match: Earbuds.boat(Race.boatGet, t.rawValue)) { [weak self] p in
            guard let self, let p, p.payload.count >= 2 else { return }
            self.toggles[t] = p.payload[1] != 0
        }
    }

    func setSpatial(_ on: Bool) {
        link.request(Race.boatSet2, [0x08, on ? 1 : 0])
        spatial = on
    }
}
