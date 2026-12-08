# boAt earbuds: control protocol notes

Everything here was learned by decompiling the official **boAt Hearables** Android app (v1.9.1,
package `com.boAt.hearables`) and checking it against a real **Nirvana Lucid** (firmware 16.0.0) from a Mac.
Anything marked *unverified* comes from reading the app's code and hasn't been tried on hardware yet.

> Not affiliated with boAt / Imagine Marketing. These notes exist so owners can control hardware they own.

---

## 1. The big picture: one app, five chip families

The boAt Hearables app isn't one protocol. It bundles SDKs for several Bluetooth chip vendors and picks one
per product. Internally a function (`Constants.g1(deviceName)`) maps the model name to a family id, using a
device list the app downloads from boAt's servers:

| id | Chip vendor / SDK | Clues in the APK | Transport |
|---|---|---|---|
| 1 | **Airoha** (MediaTek) | `com.airoha.sdk`, `com.airoha.libNativePeq` | Classic BT **RFCOMM (SPP)** — documented below |
| 3 | **Bluetrum** | `com.bluetrum.devicemanager`, `com.bluetrum.fota` | separate protocol (`AncModeRequest` etc.) |
| 4 | (in-app class `h80`) | – | separate protocol |
| 7 | (in-app class `hte`, `libhte-native-lib.so`) | – | separate protocol |
| 8 | another family | – | – |
| – | **JieLi** | `libjl_bluetooth.so`, `libjl_eq.so`, `libjl_ota_auth.so` | separate protocol |

BoatBar only speaks the **Airoha** protocol. Models the app treats like the Lucid include **Nirvana Lucid,
Nirvana Space, Airdopes Flex 454 ANC**, and probably **Nirvana 525ANC** too. To check whether your model is
Airoha-based, look for the SDP service below (BoatBar does this automatically).

The other families are open for contribution (see `CONTRIBUTING.md`).

---

## 2. Finding the control channel

Your Mac sees these earbuds as an ordinary classic-Bluetooth headset (A2DP/AVRCP/HFP), and RACE works over
classic RFCOMM. The Lucid **also** has a BLE control link: when the boAt app connects, the phone shows a second
device, **`Lucid_BLE`**, and the app talks to the buds over that. `Lucid_BLE` isn't advertised normally; it only
appears after tapping *Connect* in the app, so the app probably switches it on first (likely with a command over
RFCOMM; not yet captured) (the RACE relay list `0x0D00` then gains a
type `02` entry). The same RACE commands work over RFCOMM, which is what BoatBar uses. An SDP query shows, alongside the audio profiles:

| SDP record | Service class UUID | RFCOMM channel (on a Lucid) |
|---|---|---|
| "SerialPort" | `00000000-0000-0000-0099-AABBCCDDEEFF` ← **Airoha RACE** | **3** |
| (unnamed) | `DF21FE2C-2515-4FDB-8886-F12C4D67927C` | 7 (purpose unknown; the app never references it) |

⚠️ **Pitfall:** on macOS, `IOBluetoothSDPServiceRecord.getRFCOMMChannelID()` returned **1** for the RACE record,
but the protocol descriptor list (attribute `0x0004`) actually says **3**. Opening channel 1 fails with
`kIOReturnError`. Always parse attribute 4 yourself: find the `{UUID 0x0003, uint channel}` sequence.
`Sources/Race.swift → RaceLink.raceChannel(of:)` does this.

Other UUIDs the app knows, for its BLE-based Airoha products (probably what `Lucid_BLE` uses; unchecked):
`5052494D-2DAB-0341-6972-6F6861424C45` (reads "PRIM…AirohaBLE" in ASCII),
`43484152-2DAB-3241-…` / `43484152-2DAB-3141-…` (TX/RX characteristics), and `49535343-…` (Microchip transparent UART).

---

## 3. RACE framing

```
 byte 0   byte 1   bytes 2-3        bytes 4-5        bytes 6…
 0x05     type     length (LE16)    command id (LE16) payload
                   = 2 + payload.count
```

| type | meaning |
|---|---|
| `0x5A` | command (host → earbuds) |
| `0x5B` | response (earbuds → host) |
| `0x5D` | indication / notification (earbuds → host, unsolicited or a delayed result) |
| `0x5C` | another notification type the SDK also accepts |

The low nibble of byte 0 is always `5`. The SDK ORs flag bits into the high nibble for relayed or partner
traffic. Responses echo the command id. Most responses start their payload with a **status** byte
(`00` = success, `FF` = rejected).

Responses can come back split across RFCOMM reads, or several in one read, so buffer the stream and cut frames using
the length field.

---

## 4. Verified commands (Nirvana Lucid)

All examples are the exact bytes on the wire.

### 4.1 Noise control: `0x0E06`

| Action | Command | Response |
|---|---|---|
| ANC / passthrough **on** with filter *F* | `05 5A 06 00 06 0E 00 0A F 01` | `05 5B 08 00 06 0E <st> 0A F 01 …` |
| **Off** | `05 5A 04 00 06 0E 00 0B` | `05 5B 08 00 06 0E 00 0B …` |
| Passthrough gain (×100, LE16) | `05 5A 06 00 06 0E 00 0F <g lo> <g hi>` | `05 5B 08 00 06 0E 00 0F <g lo> <g hi> <?> C5` |

Filter values (from the SDK's `UI_ANC_FILTER` → device mapping):

| F | Meaning | boAt app label |
|---|---|---|
| `0` | off (use the `0B` command instead) | Off |
| `1` | ANC 1 | Mild *(assumed)* |
| `2` | ANC 2 | Moderate *(assumed)* |
| `3` | ANC 3 | **"ANC"** (the app's notification shortcut uses this) |
| `4` | ANC 4 | – (accepted and read back on the Lucid; the app never offers it, audible effect unknown) |
| `5` | Passthrough 1 | ⚠️ crashes the Lucid |
| `6` | Passthrough 2 | the app's notification shortcut uses this; ⚠️ crashes the Lucid |
| `7` | Passthrough 3 | ⚠️ crashes the Lucid |
| `0A` | **Ambient on the Lucid** | what the boAt app's Ambient and the touch controls set; write with type `04` (below) |

**Ambient on the Lucid is filter `0A`, not 5–7.** With Ambient switched on from the boAt app, `0x0901` module 5
reads `00 0A 00 00`; nothing else in the status modules or boAt toggles changes.

The last byte of the on-command is a **type**, not a constant: `01` = ANC, `04` = passthrough. Filter `0A` is
rejected (`FF`) with types `00`–`03` and accepted with `04`:

| Action | Command | Response |
|---|---|---|
| **Ambient on** (Lucid) | `05 5A 06 00 06 0E 00 0A 0A 04` | `05 5B 08 00 06 0E 00 0A 0A 04 …`, then module 5 reads `0A` |

Verified on a Nirvana Lucid (Dec 2026): it sounds the same as the app's Ambient, the buds stay connected (the
partner keeps its relay id), and switching between Off, ANC `1`–`3` and Ambient in any order works.

⚠️ Filters `5`–`7` are accepted and read back, but on the Lucid they make the buds **restart** (they drop off
Bluetooth and the partner rejoins under a new relay id) and, with a raised passthrough gain, produced a loud
feedback squeal. Don't send them to a Lucid. BoatBar only sends Off and ANC `1`–`3`.

The response to a set is sometimes missing even though the change took effect, so always confirm with a read.

⚠️ **Noise control only changes the earbud you send it to.** On the Lucid, `0x0E06` to the connected bud leaves the
other one as it was (seen: connected bud Off, partner still Ambient; ANC audible in one ear only). Send the same
command to the partner through the relay (§4.7) too:
`05 5A 0E 00 01 0D 05 <id> 05 5A 06 00 06 0E 00 0A 03 01` → ack, then the partner's wrapped `0E06` response. Read
each bud's state back with a relayed `0x0901` module 5. The firmware does this itself in its own flows: turning
Speak-Thru off made the connected bud relay `0E06 00 0A 03 01` to the partner unprompted. Game mode (`0x1101`) and the
boAt toggles (`0x0320`) *are* passed on by the firmware, so they need only one command.

While **Speak-Thru** is on, module 5 reports filter **`0B`**; it goes back to the previous filter when Speak-Thru
turns off.

The final `01` is the "ANC filter mode" (the app always sends 1).

**Passthrough gain** is acked, and the value then shows up as the gain field of `0x0901` module 5
(`… 05 00 00 04 64 00` after setting 100), not in module 7, which stays `00 00`. Units and safe range are unknown
(maybe dB × 100), and it's unclear whether it changes the sound, so BoatBar doesn't expose it.

⚠️ **Don't write it casually.** The value survives a disconnect and reconnect, and after it was set to 100 (`64 00`),
noise cancellation stopped working on the Lucid. Writing `0000` back only stuck after switching to an ambient
filter first; in off/ANC it was acked with `04` and ignored. The Lucid's normal value is `00 00`.

On power-up the Lucid reported filter **`0x0A`**, i.e. it started in Ambient (see above).

### 4.2 Read status: `0x0901` ("MMI get"), keyed by module id

| Module | Command | Response payload after the id |
|---|---|---|
| `0x0005` ANC | `05 5A 04 00 01 09 05 00` | `05 00 <st> <filter> <gain LE16>` |
| `0x0000` EQ preset | `05 5A 04 00 01 09 00 00` | `00 00 <st> <preset idx>` |
| `0x0006` game mode | `05 5A 04 00 01 09 06 00` | `06 00 <st> <0/1>` |
| `0x0007` passthrough gain | `05 5A 04 00 01 09 07 00` | `07 00 <st> <gain LE16>` (Lucid: `00 00`) |

Other modules on the Lucid: `01` → `00 01`, `02` → `00 01 00 00`, `03` → `00 00`, `0A` → `00 00`, `0B` → `00 00`
(meaning unknown). `04`, `08`, `09`, `0C`–`10` and `65`–`68` are rejected (`FF`).

The earbuds also push `0x5C`/`0x5D` frames with id `0x0901` when their state changes on the device.

### 4.3 EQ preset select: `0x0900`

`05 5A 05 00 00 09 00 00 <idx>` → `05 5B 05 00 00 09 00 00 00`, then an indication `05 5D 06 00 24 00 02 01 01 00`.

On the Lucid, **idx 1** is the default boAt sound. **idx 2** is the slot where the app writes its custom/preset EQ
(the app builds every non-default preset as custom IIR bands and stores them in index 2).

Writing **custom EQ bands** is a multi-step flow: up to 10 biquads (freq, Q, gain) for several sample rates
(44.1/48/88.2/96 kHz). The coefficients are computed in `com.airoha.libNativePeq` (pure Java, not a `.so`)
before they're sent. **Not implemented yet**; it's a good next contribution.

### 4.4 Battery: `0x0CD6`

`05 5A 03 00 D6 0C <role>`: role `00` = agent (the earbud connected to the Mac), `01` = partner.
You get an ack `05 5B 03 00 D6 0C 00`, then the value arrives as an **indication**:
`05 5D 05 00 D6 0C 00 <role> <percent>` (for example `…00 00 58` = 88 %).
On the Lucid, asking for role `01` (or `02`) returns `FF`: the partner's battery has to be **relayed** (§4.7).

### 4.7 Talking to the other earbud: relay `0x0D00` / `0x0D01`

Only one earbud (the *agent*) holds the link to the Mac. Commands for the other one (the *partner*) are wrapped.

1. **Find the partner:** `05 5A 02 00 00 0D` → `05 5B 08 00 00 0D 00 00 05 0C 03 05`. Read the payload as
   `<type id>` pairs from the start; the pair whose type is `05` is the partner (here **`05 0C`**).
2. **Relay a command:** `0x0D01` with payload `<type id>` followed by the **whole inner frame**. Partner battery:
   `05 5A 0B 00 01 0D 05 0C 05 5A 03 00 D6 0C 00`
   → ack `05 5B 03 00 01 0D 00`
   → `05 5D 0B 00 01 0D 05 0C 05 5B 03 00 D6 0C 00` (the partner's response, wrapped)
   → `05 5D 0D 00 01 0D 05 0C 05 5D 05 00 D6 0C 00 00 60` (the partner's battery indication: 96 %).

The earbuds also **push** this list as an indication (`05 5D … 00 0D …`) whenever the partner leaves or rejoins.
Putting the partner in the case and closing the lid gave `05 5D 06 00 00 0D 00 00 03 05` (no partner). Opening it
again gave `05 5D 08 00 00 0D 00 00 05 07 03 05`: the partner came back as **`05 07`**, not `05 0C`, so don't cache the id.

Inside the relay the partner answers as role `00` (itself). In the app this is class `qla` (wrapper) and `mp8` (find partner).

### 4.8 Game mode (low latency): `0x1101`

MMI key action. `05 5A 04 00 01 11 A4 00` = on, `05 5A 04 00 01 11 A5 00` = off, ack `05 5B 03 00 01 11 00`.
Read it back with `0x0901` module `06` (§4.2). App classes `lr8` (set) / `cq8` (get).

### 4.5 boAt feature toggles: `0x0320` set / `0x0321` get

These are boAt's own extensions, implemented on top of RACE (the app's class `fma`).

| Feature byte | Feature | Set (on / off) | Get | Lucid default |
|---|---|---|---|---|
| `00` | **In-ear detection** (auto play/pause) | `05 5A 04 00 20 03 00 01/00` | `05 5A 03 00 21 03 00` | on |
| `01` | **Multipoint** / dual pairing | `05 5A 04 00 20 03 01 01/00` | `05 5A 03 00 21 03 01` | on |
| `03` | **Speak-thru** | `05 5A 04 00 20 03 03 01/00` | `05 5A 03 00 21 03 03` | off |
| `05` | unknown | – | `05 5A 03 00 21 03 05` | returns `0E` |
| `06` | **In-ear detection tone / call switching** (needs `00` on) | `05 5A 04 00 20 03 06 01/00` | `05 5A 03 00 21 03 06` | off |

A get response is `05 5B 04 00 21 03 <feature> <value>`, **with no status byte**. Unsupported features answer
`02` (on the Lucid: `02`, `04`, `07`–`10`). Feature `05` changes over time (`0E` one day, `0D` later). It's not the
volume; maybe a counter or level of some kind.

### 4.6 Second boAt table: `0x0322` / `0x0323`

| Feature | Set | Get | Notes |
|---|---|---|---|
| `08` **Spatial audio** | `05 5A 04 00 22 03 08 01/00` | `05 5A 03 00 23 03 08` | The Lucid doesn't answer, so it's not supported there |

---

## 5. Found in the app but not tested

| What | Bytes / location | Notes |
|---|---|---|
| Media keys via MMI | `05 5A 04 00 01 11 <key> 00`, keys `55 5A 5B 58 57` | Used by the app's "Music control" diagnostic screen |
| Which bud is the agent | `0x0CD4`, no payload | Lucid: `FF` (rejected), directly and relayed |
| SDK / firmware version | `0x0301`, no payload; ASCII string in the response | Lucid: no answer directly; relayed to the partner it returns `FF` |
| Device config get / set | `0x2C83 <id LE16>` / `0x2C82 <id LE16> <value>`; id `0` touch lock, `1` auto power-off (`<en LE16> <min LE16>`), `6` sidetone level, `7` sidetone on | Lucid: no answer to ids 0/1/6/7, directly or relayed to the partner (re-checked Dec 2026) |
| Find my buds | `0x2C01 <led> <tone> <channel>` | Same `0x2Cxx` family, so probably unsupported on the Lucid; untested |
| Charging case battery | The SDK only gets it as a pushed `0x0901` notification: `05 5D 06 00 01 09 67 00 00 <level>` (module `103`; `101` agent, `102` partner, `104` TWS state; parser in `se.k`) | Lucid: never pushed, even with a bud in the case and the lid closed and opened; `0x0901` module `0x67` is rejected. Probably no case reporting on this model |
| Diagnostic/reset? | `05 5A 04 00 01 11 95 00` | Sent from smart-diagnosis screens; don't send it casually |
| Mimi hearing profile | ids `0x1000`/`0x1001` (`dh4` class) | Part of the "personalised sound" feature |
| Touch-control remapping | Airoha `setGestureStatus` | Lucid options: single tap → default/disable/next/prev/vol±; double tap L → default/disable/next/vol±; R → default/disable/prev/vol± |
| Auto play/pause, device rename, sidetone, leakage/sealing test | Airoha SDK `AirohaDeviceControl` | Generic Airoha commands; payloads are in the SDK's `*Stage` classes |
| Firmware update (FOTA) | Airoha OTA classes | Risky; best left to the official app |

The decompiled SDK names each command class `MmiStage…` (for example `MmiStageAncOn`, `MmiStageGetAncStatus`), and
each one logs its name. Searching the decompiled sources for those strings is the quickest way to find the bytes for
a new feature.

---

## 6. How this was reverse-engineered (repeatable recipe)

1. **Get the real APK.** Install boAt Hearables from the Play Store on an Android phone, enable USB debugging, then:
   ```bash
   adb shell pm list packages | grep -i boat          # com.boAt.hearables
   adb shell pm path com.boAt.hearables               # base.apk + split_config.*.apk
   adb pull <path to base.apk>
   ```
   Third-party APK mirrors are risky. One "boAt Hearables" download from Aptoide turned out to be Aptoide's own
   ad-heavy installer, with no boAt code in it.
2. **Decompile:** `brew install jadx && jadx -d out base.apk`. Check `split_config.arm64_v8a.apk` for native
   libraries; their names reveal the chip SDKs.
3. **Find the transport.** Grep for `UUID.fromString`, `createRfcommSocket`, `BluetoothGatt`. The Airoha SPP UUID
   showed up in a tiny obfuscated class (`pae`).
4. **Find the device-specific branches.** Grep for your model's exact name (`"Nirvana Lucid"`). It shows which
   screens and features the app turns on for it.
5. **Follow the API down to bytes.** `AirohaDeviceControl.setAncSetting` → flow → `se.X()` → class `bp8`
   (`MmiStageAncOn`), which builds `{00, 0A, filter, mode}` for command `3590 = 0x0E06`. The framing lives in class
   `hma`.
6. **Probe the hardware from a Mac.** Query SDP, open the RFCOMM channel, and send **read-only** commands first
   (status, battery). Only then try writes, reading the state back after each one. `tools/race` does exactly this.

### macOS gotchas

* A command-line binary that touches Bluetooth gets **killed by TCC (SIGABRT)** unless it's inside an `.app`
  bundle whose Info.plist has `NSBluetoothAlwaysUsageDescription`. Launch it with `open`, and use
  `open -W --stdout <file> App.app --args …` to capture its output.
* See the RFCOMM channel-number pitfall in §2.
* Ad-hoc signed rebuilds change the code signature, so macOS may ask for Bluetooth permission again.

---

## 7. Open questions

* What do the other type bytes (`02`, `03`, …) select, and are there other passthrough filters besides `0A`?
* What does the app send to make the earbuds start advertising `Lucid_BLE`?
* What is boAt feature `05` (returns `0x0E`)?
* Does any Airoha boAt model push the case battery (module `0x67`)? The Lucid doesn't.
* Which side (L/R) is the agent? `0x0CD4` is rejected.
* Which ANC levels (1–4) does each model actually implement?
* What is the RFCOMM service `DF21FE2C-…` on channel 7 for?
* What are the protocols for the Bluetrum / JieLi / other families?
