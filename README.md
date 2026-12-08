# BoatBar

Control your **boAt earbuds from the Mac menu bar**: noise cancellation, ambient mode, EQ, in-ear detection,
multipoint and more, without the boAt Hearables phone app.

A small native app (Swift + SwiftUI, under 1 MB, no Electron). It only talks to the earbuds when you open the panel
or change a setting.

<img src="screenshot.png" width="300" alt="BoatBar panel">

## Supported earbuds

BoatBar speaks the **Airoha RACE** protocol, which boAt uses on its Airoha-based models. Every feature is
probed when you open the panel, and anything a model doesn't answer is hidden.

| Model | Status |
|---|---|
| Nirvana Lucid | ✅ tested: noise control, EQ preset, battery (both buds), in-ear detection (+tone), multipoint, speak-thru, game mode |
| Nirvana Space, Airdopes Flex 454 ANC, Nirvana 525ANC | 🟡 should work (the boAt app treats them like the Lucid); please report back |
| Other boAt models | ❓ BoatBar only appears if the earbuds expose the Airoha RACE service. Models on Bluetrum/JieLi/other chips use different protocols; see [CONTRIBUTING](CONTRIBUTING.md) |

Got a different model working (or not)? Open an issue with the output of `tools/race list`.

## Install

Requirements: macOS 13 or later, and the Xcode command-line tools (`xcode-select --install`).

```bash
git clone https://github.com/vaaibhavsharma/BoatBar.git && cd BoatBar
./build.sh            # builds a universal app, installs it to /Applications and launches it
```

* Pair and connect your earbuds in **System Settings → Bluetooth** first, then click the earbuds icon in the menu bar.
* On first launch, macOS asks for **Bluetooth** permission. Allow it.
* Turn on **Launch at Login** from the panel if you want it to start with your Mac.
* `./build.sh --no-open` builds and installs without launching.

The app is ad-hoc signed (not notarized), so every rebuild may trigger the Bluetooth permission prompt again.

## Features

| Feature | Notes |
|---|---|
| Battery | both earbuds: the other bud is read by relaying through the connected one |
| Noise control | Off · Ambient · Noise Cancellation (Mild / Moderate / Max) |
| Equalizer | boAt Signature, or the custom EQ you last saved in the boAt app |
| In-Ear Detection, In-Ear Detection Tone, Multipoint, Speak-Thru | switches |
| Game Mode | low-latency audio switch |
| Spatial Audio | appears only on models that support it |
| Several connected pairs | device switcher at the top of the panel |
| Battery in menu bar | optional: shows the lower bud's percentage next to the menu bar icon |
| Low battery alerts | optional notification at 20 % and 10 % |
| Noise shortcut | optional global **⌃⌥N** cycles ANC → Ambient → Off, with an on-screen popup |
| Mode on connect | set ANC / Ambient / Off automatically whenever the earbuds connect |

The optional features are under **Settings** at the bottom of the panel.

Not yet: custom EQ bands, touch-control remapping, firmware updates. The Lucid doesn't report its charging case battery at all.
Find-my-buds, touch lock and auto power-off exist in the boAt app but the Lucid doesn't answer them (see `docs/PROTOCOL.md`).

## Project layout

```
Sources/
  Race.swift      RACE framing + RFCOMM link (channel discovery, request queue, stream parsing)
  Earbuds.swift   high-level features on top of RACE (probe, read, write)
  Store.swift     finds connected compatible earbuds, follows connect/disconnect
  main.swift      SwiftUI menu bar panel
  Extras.swift    settings, global shortcut, on-screen popup, low-battery notifications
tools/
  snoop.py        decodes RACE commands from an Android Bluetooth snoop log (see CONTRIBUTING.md)
  race            command-line tool for sending raw RACE commands (for exploring new features/models)
docs/
  PROTOCOL.md     everything known about the protocol, plus how it was reverse-engineered
build.sh          build + install script
```

## Troubleshooting

* **Icon shows "No earbuds connected":** make sure the earbuds are connected (not just paired) in Bluetooth settings.
  Run `tools/race list` to check whether your model exposes the RACE service.
* **Stuck on "Connecting…":** only one app can hold the earbuds' control channel at a time. Close the boAt app on a
  phone that's connected to the same earbuds, then reopen the panel.
* `open /Applications/BoatBar.app --args --preview` also shows the panel in a normal window
  (add a file path after `--preview` to save a PNG of it).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/PROTOCOL.md](docs/PROTOCOL.md). Supporting more models and
features is very welcome.

## License

[MIT](LICENSE)

## Disclaimer

Unofficial project, not affiliated with or endorsed by boAt / Imagine Marketing Ltd. "boAt" and product names are
trademarks of their owners. The protocol was worked out for interoperability with hardware the author owns. It uses
the same commands as the official app, but use it at your own risk.
