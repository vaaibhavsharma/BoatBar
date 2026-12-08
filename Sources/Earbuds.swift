import Foundation
import Combine
import IOBluetooth

/// High-level controls for one pair of Airoha-based boAt earbuds.
/// Every feature is probed on refresh; anything the earbuds don't answer stays `nil` and is hidden in the menu.
final class Earbuds: ObservableObject {
    enum NoiseMode: Equatable {
        case off, anc(UInt8), ambient, other(UInt8)
        /// Ambient on the Nirvana Lucid: filter 0x0A, written with type 04 (passthrough) instead of 01 (ANC).
        /// This is what the boAt app and the touch controls set. The generic passthrough filters 5–7 crash the Lucid.
        static let ambientFilter: UInt8 = 0x0A
        static let ancType: UInt8 = 0x01, passthroughType: UInt8 = 0x04
        init(filter: UInt8) {
            switch filter {
            case 0: self = .off
            case 1...4: self = .anc(filter)
            case NoiseMode.ambientFilter: self = .ambient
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

    /// Battery of the earbud the Mac is connected to (the "agent").
    @Published private(set) var battery: Int?
    /// Battery of the other earbud, read by relaying through the connected one. nil when it isn't reachable.
    @Published private(set) var partnerBattery: Int?
    @Published private(set) var gameMode: Bool?
    @Published private(set) var noise: NoiseMode?
    @Published private(set) var eqIndex: UInt8?
    @Published private(set) var toggles: [Toggle: Bool] = [:]
    @Published private(set) var spatial: Bool?

    @Published private(set) var linkOpen = false

    /// Lowest battery of the two earbuds, for the menu bar and alerts.
    var lowestBattery: Int? {
        [battery, partnerBattery].compactMap { $0 }.min()
    }

    /// Relay destination of the partner earbud (from 0x0D00), found once per connection.
    private var partnerDst: [UInt8]?

    /// ANC level to return to when cycling back into noise cancellation.
    private(set) var lastANCLevel: UInt8 = 3

    init(device: IOBluetoothDevice) {
        self.device = device
        link = RaceLink(device: device)
        link.onClose = { [weak self] in self?.linkOpen = false; self?.partnerDst = nil }
        link.onOpen = { [weak self] in self?.linkOpen = true }
        link.onIndication = { [weak self] pkt in
            // Battery changes, or a mode switched from the earbud's touch controls.
            if pkt.id == Race.battery { self?.parseBattery(pkt) }
            else if pkt.id == Race.mmiGet || pkt.id == Race.anc { self?.refreshNoise() }
            else if pkt.id == Race.relayDst { self?.partnerChanged(pkt) }
        }
        link.onPartnerIndication = { [weak self] pkt in
            if pkt.type == Race.indication, pkt.id == Race.battery, let p = Earbuds.batteryPercent(pkt) {
                self?.partnerBattery = p
            }
        }
    }

    static func isCompatible(_ d: IOBluetoothDevice) -> Bool { RaceLink.raceChannel(of: d) != nil }

    // MARK: reads

    func refresh() {
        refreshBattery()
        refreshNoise()
        link.request(Race.mmiGet, [0x06, 0x00], match: Earbuds.mmi(6)) { [weak self] p in
            guard let self, let p, p.payload.count >= 4, p.payload[2] == 0 else { return }
            self.gameMode = p.payload[3] != 0
        }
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
        link.request(Race.battery, [0x00], match: Earbuds.isBattery) { [weak self] p in
            if let p { self?.parseBattery(p) }
        }
        refreshPartnerBattery()
    }

    /// Runs `body` with the partner earbud's relay destination, looking it up first if needed (0x0D00).
    /// Calls `missing` instead when the partner isn't connected (e.g. in the case).
    private func withPartner(missing: @escaping () -> Void = {}, _ body: @escaping ([UInt8]) -> Void) {
        if let dst = partnerDst { body(dst); return }
        link.request(Race.relayDst, [], done: { [weak self] p in
            guard let self else { return }
            guard let dst = p.flatMap(Earbuds.partner(in:)) else { missing(); return }
            self.partnerDst = dst
            body(dst)
        })
    }

    /// The partner earbud answers the same battery command (role 00 = itself) when it's relayed to it.
    private func refreshPartnerBattery() {
        withPartner(missing: { [weak self] in self?.partnerBattery = nil }) { [weak self] dst in
            self?.link.relay(to: dst, Race.battery, [0x00], match: Earbuds.isBattery) { [weak self] p in
                guard let self else { return }
                self.partnerBattery = p.flatMap(Earbuds.batteryPercent)
                if p == nil { self.partnerDst = nil }   // look the partner up again next time
            }
        }
    }

    /// The earbuds push 0x0D00 when the partner leaves or rejoins (e.g. put in the case), and its relay id can change.
    private func partnerChanged(_ p: RacePacket) {
        partnerDst = Earbuds.partner(in: p)
        if partnerDst == nil { partnerBattery = nil } else { refreshPartnerBattery() }
    }

    /// 0x0D00 lists relay destinations as <type id> pairs; type 05 is the partner earbud.
    private static func partner(in p: RacePacket) -> [UInt8]? {
        let b = p.payload
        guard b.first == 0 else { return nil }
        return stride(from: 0, to: b.count - 1, by: 2).first { b[$0] == 0x05 }.map { [0x05, b[$0 + 1]] }
    }

    private static func isBattery(_ p: RacePacket) -> Bool { p.type == Race.indication && p.id == Race.battery }

    private static func batteryPercent(_ p: RacePacket) -> Int? {
        guard p.payload.count >= 3, p.payload[0] == 0, p.payload[2] <= 100 else { return nil }
        return Int(p.payload[2])
    }

    private func parseBattery(_ p: RacePacket) {
        if let pct = Earbuds.batteryPercent(p) { battery = pct }
    }

    func refreshNoise() {
        link.request(Race.mmiGet, [0x05, 0x00], match: Earbuds.mmi(5)) { [weak self] p in
            guard let self, let p, p.payload.count >= 4, p.payload[2] == 0 else { return }
            self.noise = NoiseMode(filter: p.payload[3])
            self.remember(self.noise)
        }
    }

    private static func mmi(_ module: UInt8) -> (RacePacket) -> Bool {
        { $0.type == Race.resp && $0.id == Race.mmiGet && $0.payload.count >= 2 && $0.payload[0] == module && $0.payload[1] == 0 }
    }
    private static func boat(_ id: UInt16, _ feature: UInt8) -> (RacePacket) -> Bool {
        { $0.type == Race.resp && $0.id == id && $0.payload.first == feature }
    }

    // MARK: writes

    /// Noise control isn't passed on to the other earbud by the firmware (game mode and the boAt toggles are),
    /// so the same command is sent to both: directly to the connected one, relayed to the partner.
    func setNoise(_ mode: NoiseMode) {
        let payload: [UInt8]
        switch mode {
        case .off: payload = [0x00, 0x0B]
        case .anc(let f): payload = [0x00, 0x0A, f, NoiseMode.ancType]
        case .ambient: payload = [0x00, 0x0A, NoiseMode.ambientFilter, NoiseMode.passthroughType]
        case .other: return   // a mode only the earbuds know; nothing to send
        }
        link.request(Race.anc, payload)
        withPartner { [weak self] dst in
            self?.link.relay(to: dst, Race.anc, payload, match: { $0.type == Race.resp && $0.id == Race.anc }, done: { _ in })
        }
        noise = mode
        remember(mode)
        refreshNoise()
    }

    private func remember(_ mode: NoiseMode?) {
        if case .anc(let l) = mode, (1...3).contains(l) { lastANCLevel = l }
    }

    /// ANC → Ambient → Off → ANC. Returns the new mode, or nil if these earbuds have no noise control.
    @discardableResult
    func cycleNoise() -> NoiseMode? {
        guard let cur = noise else { return nil }
        let next: NoiseMode
        switch cur {
        case .anc: next = .ambient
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

    /// Low-latency "game mode": an MMI key action, read back from module 6.
    func setGameMode(_ on: Bool) {
        link.request(Race.mmiKey, [on ? 0xA4 : 0xA5, 0x00])
        gameMode = on
        link.request(Race.mmiGet, [0x06, 0x00], match: Earbuds.mmi(6)) { [weak self] p in
            guard let self, let p, p.payload.count >= 4, p.payload[2] == 0 else { return }
            self.gameMode = p.payload[3] != 0
        }
    }

    func setSpatial(_ on: Bool) {
        link.request(Race.boatSet2, [0x08, on ? 1 : 0])
        spatial = on
    }
}
