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
