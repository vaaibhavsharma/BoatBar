#!/usr/bin/env python3
"""Pull Airoha RACE traffic out of a Bluetooth capture: an iPhone PacketLogger trace (.pklg) or an
Android HCI snoop log (btsnoop_hci.log).

    python3 tools/snoop.py capture.pklg           # every RACE frame, decoded
    python3 tools/snoop.py capture.pklg --raw     # also non-RACE BLE writes/notifications (hex)
    python3 tools/snoop.py capture.pklg --cmds    # only what the phone sent (commands)

Works for both transports the boAt app uses: classic RFCOMM (SPP) and BLE (GATT writes/notifications,
e.g. the "Lucid_BLE" link). See CONTRIBUTING.md for how to record a capture.
"""
import struct
import sys

# Command ids we know (docs/PROTOCOL.md). Anything else prints as its hex id.
NAMES = {
    0x0301: "sdk version", 0x0320: "boAt set", 0x0321: "boAt get", 0x0322: "boAt set 2", 0x0323: "boAt get 2",
    0x0900: "EQ select", 0x0901: "MMI get", 0x0CD4: "agent side", 0x0CD6: "battery",
    0x0D00: "relay list", 0x0D01: "relay", 0x0E06: "ANC", 0x1101: "MMI key",
    0x2C01: "find me", 0x2C82: "config set", 0x2C83: "config get", 0x1000: "Mimi", 0x1001: "Mimi",
}
TYPES = {0x5A: "CMD ", 0x5B: "RESP", 0x5C: "NTF ", 0x5D: "IND "}


def hexs(b):
    return " ".join(f"{x:02X}" for x in b)


def race_frames(buf):
    """Yield (offset, type, id, payload, frame bytes) for every plausible RACE frame inside buf."""
    i = 0
    while i + 6 <= len(buf):
        b0, t = buf[i], buf[i + 1]
        if b0 & 0x0F == 0x05 and t in TYPES:
            n = buf[i + 2] | buf[i + 3] << 8
            if 2 <= n and i + 4 + n <= len(buf):
                cid = buf[i + 4] | buf[i + 5] << 8
                yield i, t, cid, buf[i + 6:i + 4 + n], buf[i:i + 4 + n]
                i += 4 + n
                continue
        i += 1


def describe(t, cid, payload, depth=0):
    s = f"{TYPES[t]} {NAMES.get(cid, f'0x{cid:04X}'):<11} {hexs(payload)}"
    if cid == 0x0D01 and len(payload) > 2:   # relay: <type id> <inner frame>
        for _, it, icid, ip, _ in race_frames(bytes(payload[2:])):
            s += f"\n{'    ' * (depth + 2)}↳ partner {payload[0]:02X}{payload[1]:02X}: " + describe(it, icid, ip, depth + 1)
    return s


def records(path):
    """Yield (H4 packet type, received?, timestamp in µs, HCI packet, truncated?) from either capture format."""
    with open(path, "rb") as f:
        magic = f.read(8)
    yield from (btsnoop if magic == b"btsnoop\0" else pklg)(path)


# PacketLogger record types -> (H4 packet type, received?)
PKLG_TYPES = {0x00: (0x01, False), 0x01: (0x04, True), 0x02: (0x02, False), 0x03: (0x02, True)}


def pklg(path):
    """Apple PacketLogger: records of <len u32> <secs u32> <usecs u32> <type u8> <data>, len counting from secs.
    Older traces are big-endian, newer ones little-endian; pick whichever gives a sane first length."""
    data = open(path, "rb").read()
    if len(data) < 13:
        sys.exit("empty or unknown capture (expected .pklg or btsnoop_hci.log)")
    be = 9 <= struct.unpack(">I", data[:4])[0] <= 0x10000
    if not be and not 9 <= struct.unpack("<I", data[:4])[0] <= 0x10000:
        sys.exit("unknown capture format (expected .pklg or btsnoop_hci.log)")
    fmt = ">III" if be else "<III"
    i = 0
    while i + 13 <= len(data):
        n, secs, usecs = struct.unpack(fmt, data[i:i + 12])
        if n < 9:
            return
        kind, body = data[i + 12], data[i + 13:i + 4 + n]
        i += 4 + n
        if kind in PKLG_TYPES:
            ptype, received = PKLG_TYPES[kind]
            yield ptype, received, secs * 1_000_000 + usecs, body, False


def btsnoop(path):
    with open(path, "rb") as f:
        hdr = f.read(16)
        datalink = struct.unpack(">I", hdr[12:16])[0]
        while True:
            h = f.read(24)
            if len(h) < 24:
                return
            orig, incl, flags, _drops, ts = struct.unpack(">IIIIq", h)
            data = f.read(incl)
            if datalink == 1002:          # H4: first byte is the packet type
                ptype, data = data[0], data[1:]
            else:                         # 1001 (HCI unencapsulated): infer from flags
                ptype = 0x04 if flags & 2 and flags & 1 else 0x01 if flags & 2 else 0x02
            yield ptype, bool(flags & 1), ts, data, orig != incl


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    path, raw, only_cmds = sys.argv[1], "--raw" in sys.argv, "--cmds" in sys.argv
    links = {}       # handle -> "BLE"/"SPP"
    partial = {}     # (handle, received) -> bytearray being reassembled
    truncated = 0
    t0 = None
    for ptype, received, ts, data, cut in records(path):
        truncated += cut
        if ptype == 0x04 and len(data) >= 2:                       # HCI event: learn which handles are LE
            ev, p = data[0], data[2:]
            if ev == 0x03 and len(p) >= 3 and p[0] == 0:          # Connection Complete (classic)
                links[p[1] | (p[2] & 0x0F) << 8] = "SPP"
            elif ev == 0x3E and len(p) >= 4 and p[0] in (0x01, 0x0A) and p[1] == 0:   # LE (Enhanced) Conn Complete
                links[p[2] | (p[3] & 0x0F) << 8] = "BLE"
            continue
        if ptype != 0x02 or len(data) < 4:
            continue
        hw = data[0] | data[1] << 8
        handle, pb = hw & 0x0FFF, (hw >> 12) & 3
        body = data[4:]
        key = (handle, received)
        if pb in (0, 2):
            partial[key] = bytearray(body)
        elif key in partial:
            partial[key] += body
        else:
            continue
        buf = partial[key]
        if len(buf) < 4 or len(buf) < 4 + (buf[0] | buf[1] << 8):
            continue                                               # wait for the rest of the L2CAP frame
        l2len, l2cid = buf[0] | buf[1] << 8, buf[2] | buf[3] << 8
        pdu = bytes(buf[4:4 + l2len])
        del partial[key]

        if t0 is None:
            t0 = ts
        when = f"{(ts - t0) / 1e6:8.3f}s"
        arrow = "←" if received else "→"
        link = links.get(handle, "LE?" if l2cid == 0x0004 else "SPP?")

        found = False
        for _, t, cid, payload, _ in race_frames(pdu):
            found = True
            if only_cmds and t != 0x5A:
                continue
            print(f"{when} {arrow} {link:4} {describe(t, cid, payload)}")
        if raw and not found and l2cid == 0x0004 and pdu and pdu[0] in (0x12, 0x52, 0x1B, 0x1D):
            op = {0x12: "write", 0x52: "write-nr", 0x1B: "notify", 0x1D: "indicate"}[pdu[0]]
            att = pdu[1] | pdu[2] << 8 if len(pdu) >= 3 else 0
            if not (only_cmds and received):
                print(f"{when} {arrow} {link:4} ATT {op} h=0x{att:04X} {hexs(pdu[3:])}")
    if truncated:
        print(f"\nnote: {truncated} packets were truncated in the log. On the phone, set the snoop log to "
              "'Enabled' (not 'Filtered') and record again.", file=sys.stderr)


if __name__ == "__main__":
    main()
