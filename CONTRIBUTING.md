# Contributing

Thanks for helping. The most useful contributions are **reports from other models** and **new features**.

## Report your model

1. Connect your earbuds to the Mac and run `tools/race list`. Does it show "RACE on RFCOMM n"?
2. Quit BoatBar, then run the read-only checks:
   ```bash
   tools/race 0901:0500 0901:0000 0CD6:00 0321:00 0321:01 0321:03 0321:06 0323:08
   ```
3. Open an issue with the model name, firmware version (System Information → Bluetooth), and the output.
   (Remove the Bluetooth address if you'd rather keep it private.)

## Add a feature (Airoha models)

1. Find the command in [docs/PROTOCOL.md](docs/PROTOCOL.md). If it isn't there, find it in the decompiled boAt app
   (recipe in PROTOCOL.md §6; grep for `MmiStage…` class names).
2. Try it with `tools/race`, **reads first**. Read the state back after every write.
3. Add it to `Earbuds.swift` (probe it in `refresh()`, publish the state, add a setter), then add UI in `main.swift`.
   Hide the control when the earbuds don't answer, so other models aren't affected.
4. Document the bytes in PROTOCOL.md, including what you verified and on which model.

Good next tasks:

* **Custom EQ bands** (Airoha PEQ: biquad coefficients, see PROTOCOL.md §4.3)
* **Partner bud battery** (probably a relayed RACE command)
* **Live updates**: react to `0x5D` indications when the mode changes on the earbuds themselves
* **Release the channel when idle**, so a phone running the boAt app can connect at the same time
* Touch-control remapping, find-my-buds
* A proper app icon, notarized release builds, a Homebrew cask

## Record what the boAt app sends

The fastest way to learn a feature's exact bytes is to record the boAt Hearables app using it, then decode the
recording with `tools/snoop.py` (it reads iPhone `.pklg` and Android `btsnoop_hci.log` files, over classic RFCOMM
and BLE alike). On the Lucid the app opens a BLE link (`Lucid_BLE`) that only appears after you tap **Connect** in
the app, so start recording before that.

In both cases, record **one session**: force-quit the boAt app, open it, tap **Connect**, then use each feature
once, about 5 seconds apart, and note the order. For example: each EQ preset → a custom EQ change → every toggle on
and off → game mode → touch-control remap → find my buds → any other screen (sound personalisation, device info).

### iPhone

1. **Install Apple's Bluetooth logging profile** on the iPhone: on
   [developer.apple.com/bug-reporting/profiles-and-logs](https://developer.apple.com/bug-reporting/profiles-and-logs/)
   (free Apple ID) pick *Bluetooth* for iOS, open it on the iPhone, and install it in Settings (it then appears under
   *General → VPN & Device Management*). Restart the iPhone if it asks.
2. **Get PacketLogger** on the Mac: download *Additional Tools for Xcode* (same site, Downloads) and open
   `Hardware/PacketLogger.app`.
3. **Record:** connect the iPhone by USB (trust the Mac), start a new iOS trace in PacketLogger (File menu), then do
   the session above. Stop and save the trace as a `.pklg` file.
4. **Decode:** `python3 tools/snoop.py capture.pklg --raw`
5. Remove the profile afterwards (it also expires on its own after a few days).

### Android

1. **Turn on the log.** Settings → About phone → tap *Build number* 7 times to unlock Developer options. Then
   Developer options → *Enable Bluetooth HCI snoop log* → **Enabled** (not "Filtered", which cuts the payloads).
   Turn Bluetooth off and on again so a fresh log starts.
2. **Record** the session above.
3. **Get the log onto the Mac** (USB debugging on):
   ```bash
   adb bugreport bugreport.zip
   unzip -o bugreport.zip 'FS/data/misc/bluetooth/logs/*' -d snoop
   ```
   The file is `btsnoop_hci.log` (the path varies by phone; `unzip -l bugreport.zip | grep btsnoop` finds it).
4. **Decode it:**
   ```bash
   python3 tools/snoop.py snoop/FS/data/misc/bluetooth/logs/btsnoop_hci.log --raw
   ```
   `→` is the phone sending, `←` the earbuds answering. Match the timestamps to the order from step 2.
5. Turn the snoop log off again in Developer options.

The recordings hold *all* Bluetooth traffic while they run (other devices too), and an Android bug report holds much
more than that. Keep them private: share the decoded output, not the files.

## Add another chip family (Bluetrum, JieLi, …)

The boAt app ships SDKs for several vendors (PROTOCOL.md §1). A new family needs:

* a way to detect it (an SDP UUID, or BLE service UUIDs),
* a link class like `RaceLink` for its transport and framing,
* an implementation of the same features as `Earbuds` (noise mode, EQ, toggles, battery).

Keep the UI generic: the panel should only depend on which features exist, not on which chip is underneath.

## Code style

Plain Swift, no third-party dependencies, builds with `swiftc` via `build.sh` (no Xcode project needed). Keep the
app small and quiet: no polling, no network access.

## Safety

Don't send commands you don't understand to someone else's earbuds. Avoid anything firmware-update-related
(FOTA) and the diagnostic/reset commands listed as untested in PROTOCOL.md §5.
