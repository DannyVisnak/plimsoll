# Plimsoll

Plimsoll is a native macOS menu-bar app with a bundled command-line tool. It keeps a MacBook's charge limit at 80%, 85%, 90% or 95%. It has no account, ads, analytics or network service.

**Status: preview.** Plimsoll has not yet passed hardware acceptance. No prebuilt binary is published, so you need to build it from source.

**Test build.** 80% and 90% have been checked on one physical Mac16,13 running macOS 27.0 (26A428) while plugged in. 85% and 95% are offered only on that same Mac and have not been tested on the hardware yet. Other Macs and macOS versions are untested.

## What it does

- Provides a menu-bar app with settings and onboarding.
- Offers read-only telemetry and diagnosis on Apple Silicon Macs running macOS 14 or later, subject to validation. A diagnosis does not guarantee that your model is compatible.
- Changes charge settings only when all of these are true:
  - The Mac is a physical M4 MacBook Air (Mac16,13) running macOS 27.0 (build 26A428).
  - The charger is connected.
  - The current baseline is already verified at 80%, 85%, 90% or 95%.
  - Two independent sources agree on the current state.

If any condition is not met, Plimsoll stays read-only.

## Not available

These are not available: one-time top-up, limits below 80%, a persistent watchdog, keeping settings across restarts, broad macOS support, a Homebrew cask and unsigned binary downloads.

## Build

You need an Apple Silicon Mac with Command Line Tools.

```sh
git clone https://github.com/DannyVisnak/plimsoll.git
cd plimsoll
swift build
```

To make a local app bundle for development:

```sh
scripts/package-macos-app.sh --output dist --ad-hoc-sign
```

The bundle is ad-hoc signed for development on your own Mac. It is not Developer ID signed or notarized. Do not turn off or bypass Gatekeeper to run Plimsoll.

## CLI

| Subcommand | Effect |
|---|---|
| `doctor` | Read-only diagnosis |
| `status` | Read-only current state |
| `watch` | Read-only live view |
| `set 80`, `set 85`, `set 90`, `set 95` | May change charge settings |
| `restore` | May change charge settings |
| `uninstall` | Restores settings only; then delete the app yourself |

No command needs `sudo`.

## Restoring settings

Restore only reverses a change that Plimsoll saved for this device. Before it puts back the previous value, it checks that the saved change belongs to this device and that the current setting still matches it. If the setting is different or unknown, restore refuses. These checks only read back the value. If another tool has since chosen the same percentage, Plimsoll can't tell the two apart.

To recover manually, open **System Settings → Battery → Charging**.

## Reporting problems

Run `doctor` and read the redacted output yourself before you share it in an issue.

## License

MIT © Daniils Visnakovs. Plimsoll is a clean-room implementation and contains no GPL code.
