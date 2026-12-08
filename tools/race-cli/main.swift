// race: a tiny tool for poking Airoha RACE earbuds from a Mac. Built and run by tools/race.
//
//   race list                          connected devices and their RACE channel
//   race [-d NAME] <cmd> [<cmd> ...]   send commands and print every frame received
//
// A <cmd> is either a full frame in hex ("055A04000109 0500") or the shorthand "ID:PAYLOAD"
// ("0901:0500" builds 05 5A 04 00 01 09 05 00). ID is written big-endian, as in the docs.
import Foundation
import IOBluetooth

let args = Array(CommandLine.arguments.dropFirst())
func out(_ s: String) { print(s); fflush(stdout) }
func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }
func bytes(_ s: String) -> [UInt8]? {
    let h = s.filter { !$0.isWhitespace }
    guard h.count % 2 == 0 else { return nil }
    var r: [UInt8] = []; var i = h.startIndex
    while i < h.endIndex { let j = h.index(i, offsetBy: 2); guard let v = UInt8(h[i..<j], radix: 16) else { return nil }; r.append(v); i = j }
    return r
}
func parse(_ s: String) -> [UInt8]? {
    if let c = s.firstIndex(of: ":") {
        guard let id = UInt16(s[..<c], radix: 16), let p = bytes(String(s[s.index(after: c)...])) else { return nil }
        return Race.frame(Race.cmd, id, p)
    }
    return bytes(s)
}

let connected = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).filter { $0.isConnected() }

if args.first == "list" || args.isEmpty {
    for d in connected {
        let ch = RaceLink.raceChannel(of: d).map { "RACE on RFCOMM \($0)" } ?? "no RACE service"
        out("\(d.name ?? "?")  [\(d.addressString ?? "")]  \(ch)")
    }
    if connected.isEmpty { out("No connected Bluetooth devices.") }
    if args.isEmpty { out("\nusage: race list | race [-d NAME] <hexframe | ID:PAYLOAD> ...") }
    exit(0)
}

var rest = args
var nameFilter: String?
if rest.first == "-d", rest.count > 1 { nameFilter = rest[1].lowercased(); rest.removeFirst(2) }
let frames = rest.compactMap(parse)
guard frames.count == rest.count else { out("could not parse a command"); exit(2) }

guard let dev = connected.first(where: { d in
    RaceLink.raceChannel(of: d) != nil && (nameFilter.map { (d.name ?? "").lowercased().contains($0) } ?? true)
}) else { out("No connected device with a RACE service. Try `race list`."); exit(1) }

final class Sink: NSObject, IOBluetoothRFCOMMChannelDelegate {
    var open = false
    func rfcommChannelData(_ c: IOBluetoothRFCOMMChannel!, data p: UnsafeMutableRawPointer!, length n: Int) {
        out("RX " + hex(Array(UnsafeBufferPointer(start: p.assumingMemoryBound(to: UInt8.self), count: n))))
    }
    func rfcommChannelOpenComplete(_ c: IOBluetoothRFCOMMChannel!, status: IOReturn) { open = status == kIOReturnSuccess }
}
let sink = Sink()
var ch: IOBluetoothRFCOMMChannel?
let id = RaceLink.raceChannel(of: dev)!
out("\(dev.name ?? "?"): RFCOMM \(id)")
guard dev.openRFCOMMChannelSync(&ch, withChannelID: id, delegate: sink) == kIOReturnSuccess, let ch else { out("Could not open the channel. Only one app can hold it: quit BoatBar (or the boAt app on a connected phone) and retry."); exit(1) }
for f in frames {
    var b = f
    out("TX " + hex(b))
    _ = ch.writeSync(&b, length: UInt16(b.count))
    RunLoop.main.run(until: Date().addingTimeInterval(1.0))
}
ch.close()
