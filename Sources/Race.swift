import Foundation
import IOBluetooth

/// Airoha "RACE" protocol over classic Bluetooth RFCOMM.
/// Used by boAt earbuds built on Airoha chips (Nirvana Lucid, Nirvana Space, Airdopes Flex 454 ANC, ...).
///
/// Frame: 05 <type> <len LE16> <cmd id LE16> <payload...>   (len = 2 + payload.count)
///   type 0x5A = command, 0x5B = response, 0x5D = indication
enum Race {
    static let serviceUUID = IOBluetoothSDPUUID(bytes: [0,0,0,0, 0,0, 0,0, 0,0x99, 0xAA,0xBB,0xCC,0xDD,0xEE,0xFF] as [UInt8], length: 16)

    static let cmd: UInt8 = 0x5A, resp: UInt8 = 0x5B, indication: UInt8 = 0x5D

    // Command ids
    static let peqSetIndex: UInt16 = 0x0900   // payload 00 00 <idx>
    static let mmiGet: UInt16      = 0x0901   // payload <module LE16>; module 0 = EQ index, 5 = ANC, 6 = game mode
    static let battery: UInt16     = 0x0CD6   // payload <role>; result arrives as 0x5D indication
    static let anc: UInt16         = 0x0E06   // 00 0A <filter> <mode> = on, 00 0B = off
    static let boatSet: UInt16     = 0x0320   // boAt feature toggles: <feature> <0|1>
    static let boatGet: UInt16     = 0x0321   // <feature> -> <feature> <value>
    static let boatSet2: UInt16    = 0x0322   // second boAt table (spatial audio = 08)
    static let boatGet2: UInt16    = 0x0323
    static let mmiKey: UInt16      = 0x1101   // MMI key action; A4 00 = game mode on, A5 00 = off
    static let relayDst: UInt16    = 0x0D00   // -> status, then <type id> pairs; type 05 = partner earbud
    static let relay: UInt16       = 0x0D01   // <type id> <full inner frame>; replies come back wrapped the same way

    static func frame(_ type: UInt8, _ id: UInt16, _ payload: [UInt8]) -> [UInt8] {
        let n = UInt16(payload.count + 2)
        return [0x05, type, UInt8(n & 0xFF), UInt8(n >> 8), UInt8(id & 0xFF), UInt8(id >> 8)] + payload
    }

    /// Cuts one frame off the front of `bytes`. Returns nil when it doesn't hold a whole frame.
    static func parse(_ bytes: [UInt8]) -> (packet: RacePacket, size: Int)? {
        guard bytes.count >= 6, bytes[0] & 0x0F == 0x05 else { return nil }
        let len = Int(bytes[2]) | Int(bytes[3]) << 8
        guard len >= 2, bytes.count >= 4 + len else { return nil }
        return (RacePacket(type: bytes[1], id: UInt16(bytes[4]) | UInt16(bytes[5]) << 8,
                           payload: Array(bytes[6..<(4 + len)])), 4 + len)
    }

    /// The frame carried inside a relay (0x0D01) packet from the partner earbud.
    static func unwrapRelay(_ p: RacePacket) -> RacePacket? {
        guard p.id == relay, p.type != resp, p.payload.count > 2 else { return nil }
        return parse(Array(p.payload.dropFirst(2)))?.packet
    }
}

struct RacePacket {
    let type: UInt8
    let id: UInt16
    let payload: [UInt8]
}

/// One earbud connection: finds the RACE RFCOMM channel, keeps it open, serialises requests.
final class RaceLink: NSObject, IOBluetoothRFCOMMChannelDelegate {
    let device: IOBluetoothDevice
    private var channel: IOBluetoothRFCOMMChannel?
    private var buffer: [UInt8] = []
    private(set) var isOpen = false

    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?
    var onIndication: ((RacePacket) -> Void)?
    /// Unsolicited frames from the partner earbud, unwrapped from relay packets.
    var onPartnerIndication: ((RacePacket) -> Void)?

    private struct Pending {
        let bytes: [UInt8]
        let match: (RacePacket) -> Bool
        let done: (RacePacket?) -> Void
    }
    private var queue: [Pending] = []
    private var inFlight: Pending?
    private var timeoutWork: DispatchWorkItem?

    init(device: IOBluetoothDevice) { self.device = device }

    // MARK: discovery

    /// RFCOMM channel number of the RACE service, read straight from the SDP protocol descriptor list.
    /// (IOBluetoothSDPServiceRecord.getRFCOMMChannelID returns the wrong channel on some of these devices.)
    static func raceChannel(of device: IOBluetoothDevice) -> BluetoothRFCOMMChannelID? {
        for case let rec as IOBluetoothSDPServiceRecord in device.services ?? [] {
            guard let classes = rec.getAttributeDataElement(1), elementContains(classes, Race.serviceUUID) else { continue }
            if let proto = rec.getAttributeDataElement(4), let ch = rfcommChannel(in: proto) { return ch }
        }
        return nil
    }

    private static func elementContains(_ e: IOBluetoothSDPDataElement, _ uuid: IOBluetoothSDPUUID) -> Bool {
        if let u = e.getUUIDValue() { return u.isEqual(to: uuid) }
        for case let child as IOBluetoothSDPDataElement in e.getArrayValue() ?? [] where elementContains(child, uuid) { return true }
        return false
    }

    private static func rfcommChannel(in e: IOBluetoothSDPDataElement) -> BluetoothRFCOMMChannelID? {
        guard let items = e.getArrayValue() as? [IOBluetoothSDPDataElement] else { return nil }
        // A sequence of the form { UUID(0x0003 RFCOMM), uint channel }
        if items.count >= 2, let u = items[0].getUUIDValue(),
           u.isEqual(to: IOBluetoothSDPUUID(uuid16: BluetoothSDPUUID16(kBluetoothSDPUUID16RFCOMM))),
           let n = items[1].getNumberValue() {
            return BluetoothRFCOMMChannelID(n.uint8Value)
        }
        for child in items { if let c = rfcommChannel(in: child) { return c } }
        return nil
    }

    // MARK: connection

    func open() {
        guard channel == nil, let id = RaceLink.raceChannel(of: device) else { return }
        var ch: IOBluetoothRFCOMMChannel?
        if device.openRFCOMMChannelAsync(&ch, withChannelID: id, delegate: self) == kIOReturnSuccess {
            channel = ch
        }
    }

    func close() {
        channel?.close()
        channelGone()
    }

    private func channelGone() {
        channel = nil
        isOpen = false
        buffer.removeAll()
        timeoutWork?.cancel()
        let all = (inFlight.map { [$0] } ?? []) + queue
        inFlight = nil; queue.removeAll()
        all.forEach { $0.done(nil) }
        onClose?()
    }

    func rfcommChannelOpenComplete(_ c: IOBluetoothRFCOMMChannel!, status: IOReturn) {
        guard status == kIOReturnSuccess else { channelGone(); return }
        isOpen = true
        onOpen?()
        pump()
    }

    func rfcommChannelClosed(_ c: IOBluetoothRFCOMMChannel!) { channelGone() }

    func rfcommChannelData(_ c: IOBluetoothRFCOMMChannel!, data p: UnsafeMutableRawPointer!, length n: Int) {
        buffer += UnsafeBufferPointer(start: p.assumingMemoryBound(to: UInt8.self), count: n)
        while true {
            while let first = buffer.first, first & 0x0F != 0x05 { buffer.removeFirst() }   // resync
            guard buffer.count >= 6 else { return }
            let len = Int(buffer[2]) | Int(buffer[3]) << 8
            guard len >= 2 else { buffer.removeFirst(); continue }
            guard let (pkt, size) = Race.parse(buffer) else { return }
            buffer.removeFirst(size)
            handle(pkt)
        }
    }

    private func handle(_ pkt: RacePacket) {
        if let p = inFlight, p.match(pkt) {
            timeoutWork?.cancel()
            inFlight = nil
            p.done(pkt)
            pump()
        } else if let inner = Race.unwrapRelay(pkt) {
            onPartnerIndication?(inner)
        } else if pkt.type == Race.indication {
            onIndication?(pkt)
        }
    }

    // MARK: requests

    /// Sends a command and waits for the first packet that satisfies `match` (default: a response with the same id).
    func request(_ id: UInt16, _ payload: [UInt8],
                 match: ((RacePacket) -> Bool)? = nil,
                 done: @escaping (RacePacket?) -> Void = { _ in }) {
        let m = match ?? { $0.type == Race.resp && $0.id == id }
        queue.append(Pending(bytes: Race.frame(Race.cmd, id, payload), match: m, done: done))
        if channel == nil { open() } else { pump() }
    }

    /// Sends a command to the partner earbud through the connected one (relay 0x0D01) and waits for the first
    /// relayed frame that satisfies `match`. `done` gets the unwrapped inner frame.
    func relay(to dst: [UInt8], _ id: UInt16, _ payload: [UInt8],
               match: @escaping (RacePacket) -> Bool,
               done: @escaping (RacePacket?) -> Void) {
        request(Race.relay, dst + Race.frame(Race.cmd, id, payload),
                match: { p in Race.unwrapRelay(p).map(match) ?? false },
                done: { p in done(p.flatMap(Race.unwrapRelay)) })
    }

    private func pump() {
        guard isOpen, inFlight == nil, !queue.isEmpty, let ch = channel else { return }
        let p = queue.removeFirst()
        inFlight = p
        var bytes = p.bytes
        _ = ch.writeSync(&bytes, length: UInt16(bytes.count))
        let work = DispatchWorkItem { [weak self] in
            guard let self, let cur = self.inFlight else { return }
            self.inFlight = nil
            cur.done(nil)
            self.pump()
        }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
}
