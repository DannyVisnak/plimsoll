# Clean-room rules

Plimsoll is MIT-licensed. To keep it that way, it is written without reading
or copying source code from charge-limit projects under the GPL or under
proprietary licences. This file says what that means for anyone who
contributes.

## The rule

Do not read the source code of the projects below while working on
Plimsoll, and never paste code, comments, documentation prose or diffs from
them into this repository, an issue or a pull request.

Off-limits (source, docs prose, diffs):

- batt (charlie0129/batt), GPL-2.0
- Sail (jiraffekiller/sail), GPL-3.0
- ChargeSurf (mirakoz/ChargeSurf), GPL-2.0
- Thorion, Tilvero, 4Aiur/macos-battery-charge-limit, GPL-3.0
- smcFanControl and its `smc` tool, GPL-2.0
- OpenDente, GPL-3.0 per its listing
- AlDente legacy source, proprietary
- Ampere and "batterycharging", licence unknown: treat as off-limits
- Linux kernel SMC and battery patches, GPL

Allowed to read for approach (no copy-paste; if anything is ever taken,
its copyright notice and licence go with it into THIRD_PARTY.md):

- actuallymentor/battery, rurza/BatFi (source), zackelia/bclm,
  beltex/SMCKit, exelban/stats (all MIT)
- mhaeuser/Battery-Toolkit (BSD-3-Clause)
- Apple developer documentation and support articles
- Asahi Linux hardware documentation

## Facts versus code

Names of hardware keys, preference keys and observed behaviour are facts.
Facts are fine to use; how a GPL project implements them is not. A fact
known only from a GPL project's documentation is an unverified hint: it is
re-checked on real hardware by this project before any code depends on it.

Each hardware fact the code relies on gets a row in
[docs/PROVENANCE.md](docs/PROVENANCE.md) saying where it came from: an
Apple document, Asahi documentation, a permissively licensed project, or
one of this project's own `plimsoll doctor` reports.

## For contributors

By opening a pull request you confirm that:

1. You wrote the change yourself, or it comes from a source allowed above
   and you added its notice to THIRD_PARTY.md.
2. You did not consult the source code of an off-limits project while
   writing it.
3. Any new hardware fact has a row in docs/PROVENANCE.md.

Code written from memory of a GPL implementation counts as copying. If
hardware-facing code can't be explained from the spec and the provenance
table, a reviewer will ask for it to be rewritten from the spec.

AI-assisted contributions follow the same rules. Do not ask a tool to
reproduce or translate code from an off-limits project.

## Dependencies

Before a dependency or bundled file is added, it is pinned and its licence,
and the licences of what it pulls in, are reviewed. Its notice goes into
THIRD_PARTY.md. A dependency under the GPL or an unknown licence is not
accepted.

## Found something that looks copied?

Open an issue titled "Clean-room concern" with the file and lines. If you'd
rather not post publicly, use GitHub's private reporting: the repository's
Security tab, then "Report a vulnerability"
(https://github.com/DannyVisnak/plimsoll/security). It will be checked and,
if needed, removed and rewritten from the spec.
