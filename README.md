# Plimsoll

Set a charge limit. See if it holds.

> **Status: early. Today Plimsoll only has one working command, `plimsoll doctor`, a read-only probe.**
> It cannot set a charge limit yet.
>
> | Exists today | Planned next (a plan, not a promise) |
> |---|---|
> | Swift package with the policy logic and its tests | Set the built-in macOS charge limit |
> | `plimsoll doctor`: reads and reports, changes nothing | Charge to full once, then go back to the limit |
> | | `plimsoll status` and `plimsoll restore` |
> | | A menu-bar app |
>
> There is no release build, no app and no Homebrew cask. The code has been compiled only by CI; it has been run on 0 real Macs so far. `set`, `full`, `status`, `restore` and `uninstall` print "not available in this build yet".

Plimsoll is meant to become a small, free, MIT-licensed tool for Apple silicon MacBooks that sets the charge limit macOS already has and tells you plainly whether it is holding. Before it changes anything on anyone's Mac, it needs to know what real Macs report. That is what `doctor` is for.

## What `plimsoll doctor` does

It looks at your Mac and prints a report. It does not change any setting.

The report contains:

- Mac model, macOS version and firmware version
- battery readings
- `pmset` output
- which charge-related interfaces are present on this Mac, listed as candidates (being present does not mean they work; a route only counts as working after it has been set and observed on real hardware)
- other charge limiters it detects

It leaves out your serial number, hardware UUID, user name, host name and home folder path.

### Please run it and share the result

Reports from real Macs are the most useful contribution right now, especially because none have been collected yet.

1. Run it from source (next section) with JSON output:
   ```sh
   swift run plimsoll doctor --json --out plimsoll-doctor.json
   ```
2. Open `plimsoll-doctor.json` and read it before you post it. The redaction covers the items listed above, but you are the best judge of what else you'd rather not share.
3. Open an issue at https://github.com/DannyVisnak/plimsoll/issues and attach the file or paste its contents. Say which Mac it is in your own words if the report looks wrong.

If `doctor` crashes, hangs or prints something that makes no sense, that is worth an issue too.

## Running from source

You need:

- an Apple silicon Mac
- macOS 14 or later
- the Xcode command line tools (`xcode-select --install`)

```sh
git clone https://github.com/DannyVisnak/plimsoll.git
cd plimsoll
swift build
swift run plimsoll doctor
```

Flags for `doctor`:

- `--json` prints the report as JSON instead of text
- `--out <path>` writes the report to a file

## What Plimsoll will and will not do

**Today** it only reads. `doctor` is the whole tool.

**Planned**, in this order: set the built-in macOS charge limit (the one Apple added in macOS 26.4) and read it back to confirm; charge to full once; a `status` view of what the battery is actually doing; `restore`, which puts back the setting Plimsoll changed; then a menu-bar app. The intent is to release each step only after it has been seen working on real hardware.

**It will not:**

- Stop macOS from charging to 100% now and then. Apple says the Mac occasionally does this to keep the battery reading accurate. The plan is to show you when it happens, not to prevent it.
- Run on Intel Macs.
- Change sleep, lid-closed or display behaviour.
- Need an account or a licence key, or collect telemetry.

Plimsoll makes no promise about battery life. Many people keep a lower charge when their Mac stays plugged in; whether that helps your battery is not something this project claims.

## Is it safe?

Today, `doctor` reads system information and prints it. It does not write settings, install anything or leave anything running.

It is still new code that has not yet been run on a real Mac by this project, and it comes with no warranty (see the licence). If you'd rather wait for reports from other people first, that is a reasonable choice.

Once Plimsoll can change the charge limit, this section will say exactly what it changes, what can go wrong, and how to undo it without Plimsoll.

## Why not just use the built-in limit, AlDente or batt?

Right now Plimsoll cannot replace any of them. Use what works for you.

**The built-in limit.** Since macOS 26.4, Apple silicon Macs have a charge limit from 80% to 100% in System Settings > Battery (the info button next to Charging), a "Charge to Full Now" option and a "Set Battery Charge Limit" action in Shortcuts. If that is all you need, you don't need anything else. Plimsoll plans to build on that same limit and add a command-line tool with JSON output, a status view and a one-step restore.

**AlDente.** AlDente is the established app and does far more: heat protection, sailing mode, discharge, calibration mode, MagSafe LED control and more. The charge limiter is free; many of the other features need AlDente Pro (EUR 11.49 per year or EUR 23.99 lifetime, as of December 2026). The app is no longer open source. If you need those features, AlDente has them today.

**batt.** batt is an actively maintained open-source tool (GPL-2.0) with a command line and a menu-bar app. It can use Apple's native limit and goes further than Plimsoll plans to: a lower bound, cutting adapter power, MagSafe LED control and more. It installs through Homebrew. If those matter to you, use batt.

Plimsoll's aim is narrower: a small MIT-licensed tool for the built-in limit, with a status you can check and a restore that puts back what it changed.

## Clean room

Plimsoll is written without reading the source code of GPL-licensed or proprietary charge-limit projects, including batt, Sail and AlDente. The rules for contributors are in [CLEANROOM.md](CLEANROOM.md).

## Security

Please report security problems privately, not in a public issue. How to do that is in [SECURITY.md](SECURITY.md).

## Licence

MIT. Copyright (c) 2026 Daniils Visnakovs. See [LICENSE](LICENSE).

Apple, Mac, MacBook and macOS are trademarks of Apple Inc. Plimsoll is not affiliated with or endorsed by Apple, AppHouseKitchen (AlDente) or the batt project.
