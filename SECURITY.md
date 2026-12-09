# Security

Plimsoll is meant to change how a Mac charges, so security reports matter
here, even this early. This is a one-person project; responses are best
effort.

## Current state

The only working command today is `plimsoll doctor`, a read-only probe. It
changes no settings and installs nothing. Nothing in this repository can
set a charge limit yet, and there is no helper, no release build and no
installer.

## Reporting a problem

Please don't open a public issue for a security problem. Report it
privately through GitHub:

1. Go to https://github.com/DannyVisnak/plimsoll/security
2. Click "Report a vulnerability".

Include:

- what you found and how to reproduce it
- the commit you built from (`git rev-parse --short HEAD`), your Mac model
  and macOS version
- the output of `plimsoll doctor --json --out report.json`, if it's
  relevant (read it first; serial number, hardware UUID, user name, host
  name and home path are left out of it)

I'll try to acknowledge reports within 7 days and keep you updated until
it's resolved. If you'd like credit, say so.

## What counts

Today:

- `plimsoll doctor` changing anything on the Mac, or running anything
  other than reading
- the `doctor` report including something it promises to leave out
  (serial number, hardware UUID, user name, host name, home path)
- problems in the build or CI setup that could let someone change the code
  that people build from this repository

Later, once Plimsoll can change the charge limit:

- a way for a non-administrator, another app or a remote party to change
  the charge limit, or to reach a helper if one is ever installed
- cases where Plimsoll leaves the Mac in a limited or unexpected charging
  state and its restore does not fix it
- signing, update or install problems that could let someone swap in a
  modified build

Not in scope: macOS itself charging past the limit (documented Apple
behaviour), and problems in other charge tools.

## Supported versions

There are no releases yet. Fixes go to the `main` branch. Once releases
exist, only the latest release gets fixes, and a release found to be
unsafe will be pulled from the Releases page with a note in the README.
