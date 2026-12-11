# Security Policy

## Supported versions

Plimsoll is a source-only preview. Only the latest source in this repository is supported.

## Reporting a vulnerability

Report vulnerabilities privately at https://github.com/DannyVisnak/plimsoll/security. Do not open a public issue for a vulnerability.

Please include:

- The commit you built
- Your Mac model identifier, plus your macOS version and build
- Steps to reproduce the issue
- The expected and actual behavior
- The impact you observed
- Relevant `doctor` output, if any

`doctor` output is redacted, but read it yourself and remove anything you do not want to share before you submit.

No response time is guaranteed.

## Areas of interest

- Charge-setting writes and the conditions that gate them
- The `restore` and `uninstall` paths, including restoring values Plimsoll did not set
- Privilege handling (Plimsoll is designed to run without `sudo`)
- The source build and `scripts/package-macos-app.sh`

## Recovery

If charge settings are wrong, run `restore`. If that fails, open **System Settings → Battery → Charging** and set them by hand.
