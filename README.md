[![View Agentic Trajectory Atrain](https://img.shields.io/badge/View%20Agentic%20Trajectory-Atrain-4f7cff?style=for-the-badge)](https://liyu1981.github.io/atrain/app/r?repo=github.com/liyu1981/install-strata&ref=HEAD)

# Strata Installer

A modified copy of the [Strata Terminal](https://github.com/Niko1221/Strata/releases) installation script
that lets you install **any released version**, not just the latest one.

## Usage

### Latest release (as before)

```sh
curl -fsSL --connect-timeout 15 --max-time 120 \
  https://github.com/Niko1221/Strata/releases/latest/download/install.sh -o install.sh && sh install.sh
```

Or with this script:

```sh
sh install.sh
```

### A specific version

Give the version number as the first argument — with or without the `v` prefix:

```sh
sh install.sh 0.2.35
sh install.sh v0.2.35
```

Or via the `STRATA_VERSION` environment variable (useful when piping the script into a shell):

```sh
STRATA_VERSION=0.2.35 sh install.sh
```

Browse the available versions at
<https://github.com/Niko1221/Strata/releases>.

### Download an archive without installing

To download the Terminal archive of a version into a folder of your choice — checksum-checked,
but **nothing is installed** (no unpacking, no `strata` link) — use `-o DIR` / `--output DIR`
(or `STRATA_OUTPUT`):

```sh
sh install.sh 0.2.35 -o ~/strata-archive
# same as:
STRATA_OUTPUT=~/strata-archive sh install.sh 0.2.35
```

The file keeps its release name, e.g. `~/strata-archive/strata-control-0.1.85-linux-x86_64.tar.gz`
(the archive's own version can differ from the release tag). If the target file already exists,
the installer stops without overwriting it.

### Back up the installed Terminal and its components

`backup.sh` saves the active Terminal release, the `strata` launcher (`~/.local/bin/strata`) and the
whole `components` folder (engines, model-shape engines, Control and the updater's state) into one
archive:

```sh
sh backup.sh                          # writes ./strata-backup-<version>-<timestamp>.tar.gz
sh backup.sh -o ~/strata-backups      # or: STRATA_BACKUP_DIR=~/strata-backups sh backup.sh
```

The archive contains `terminal/<version>` with `terminal/current` linked relatively, the launcher
as `bin/strata` (preserved as a link or file), the components folder (normally `components/`), and a
`backup-manifest.txt` describing the original paths and installed components. A `.sha256` checksum
file is written beside it when `sha256sum` or `shasum` is available. Interrupted update staging
(`.s`) is left out.

It honours `STRATA_DATA_DIR`, `STRATA_COMPONENTS_DIR` and `STRATA_BIN_DIR` like the installer.
Models, chats, profiles and settings are **not** included; copy your model folders separately if
you need them.

### Restore a backup

`restore.sh` puts a backup made by `backup.sh` back in place:

```sh
sh restore.sh strata-backup-0.1.85-20261223-092907.tar.gz
```

It checks the archive against its `.sha256` file when present, validates the members and
`backup-manifest.txt` before touching anything, then restores the components folder, the Terminal
release with its `terminal/current` link, and the launcher. Files already at those paths are kept
as `<name>.before-restore-<timestamp>` instead of being deleted.

By default everything returns to the paths recorded in the backup manifest. To restore elsewhere,
pass `-o DIR` / `--data-dir DIR` (or `STRATA_DATA_DIR`), plus `--components-dir DIR` /
`STRATA_COMPONENTS_DIR` and `--bin-dir DIR` / `STRATA_BIN_DIR` as needed. For example:

```sh
sh restore.sh strata-backup-0.1.85-20261223-092907.tar.gz -o /tmp/strata-restore/strata \
  --bin-dir /tmp/strata-restore/bin
```

## What the script does

1. Detects your system, processor, and graphics card so it can fetch the right archive.
2. Downloads the Terminal archive named in the release's `install-manifest.txt` and checks its
   SHA-256 checksum.
3. Unpacks it into `${XDG_DATA_HOME:-~/.local/share}/strata/terminal/<version>` (no administrator
   rights needed; nothing outside your home is touched).
4. Verifies the release's signed feed with the Terminal it just unpacked (`strata update --check`).
   If the check fails, it removes what it unpacked and stops.
5. Puts a `strata` link in `~/.local/bin` and prints: `Installed. Run: strata launch`.

The engine (the part that talks to your graphics card) and the model are **not** part of this
installer: `strata launch` fetches the engine for your card the first time you choose a model,
from the same release folder, signed.

## Settings (all optional)

| Variable                     | Default                          | Meaning                                                                 |
|------------------------------|----------------------------------|-------------------------------------------------------------------------|
| `STRATA_VERSION`             | *(empty = latest)*               | Version to install, e.g. `0.2.35` or `v0.2.35`. Same as the first argument. |
| `STRATA_OUTPUT`              | *(unset)*                        | Download-only mode: save the checked archive into this folder and stop. Same as `-o DIR`. |
| `STRATA_FEED`                | GitHub Releases of Niko1221/Strata | URL of the release folder to use instead (e.g. a local test feed).    |
| `STRATA_DATA_DIR`            | `~/.local/share/strata`          | Where the Terminal is installed.                                       |
| `STRATA_BIN_DIR`             | `~/.local/bin`                   | Where the `strata` link is created.                                    |
| `STRATA_INSTALL_TEST_TRUST`  | *(unset)*                        | Set to `1` for a test feed: also fetch `<feed>/test-trust.json` and trust only that key for the signature check. |

Example — installing a specific version from a local test feed:

```sh
STRATA_VERSION=0.2.35 STRATA_FEED=http://127.0.0.1:8099 sh install.sh
```

## Requirements

- Linux x86_64 (NVIDIA/AMD card), Linux ARM64 (NVIDIA DGX Spark), or macOS on Apple silicon
  (Windows: use `install.ps1` from the release).
- `curl` or `wget`, `tar`, and `sha256sum` or `shasum`.

## Differences from the upstream script

The only change is version selection:

- The version can be passed as the first argument or via `STRATA_VERSION`; a bare number gets the
  `v` prefix the GitHub tags use (`0.2.35` → `v0.2.35`).
- When a version is given, the download feed points at that tag
  (`https://github.com/Niko1221/Strata/releases/download/<tag>`) instead of `latest`.
- A non-existent version fails with a clear message instead of a generic network error.
- `-o DIR` / `--output DIR` (or `STRATA_OUTPUT`) downloads the checked archive into a folder and
  stops, without installing.

Everything else — platform detection, checksum verification, signed-feed check, and install layout —
is unchanged from the upstream installer.
