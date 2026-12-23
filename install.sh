#!/bin/sh
# Strata Terminal: one-line installer for Linux (x86_64, and ARM64 on the NVIDIA DGX Spark) and macOS (Apple silicon).
#
#     curl -fsSL --connect-timeout 15 --max-time 120 https://github.com/Niko1221/Strata/releases/latest/download/install.sh -o install.sh && sh install.sh
#
# By default this installs the LATEST release. To install a specific released version, give the version number (with or without the "v"):
#     sh install.sh 0.2.35          (or: sh install.sh v0.2.35, or STRATA_VERSION=0.2.35 sh install.sh)
#
# To only download the archive of a version into a folder of your choice, WITHOUT installing anything:
#     sh install.sh 0.2.35 -o ~/strata-archive     (or: STRATA_OUTPUT=~/strata-archive sh install.sh 0.2.35)
# The archive is downloaded under its release name (e.g. strata-control-0.1.85-linux-x86_64.tar.gz), its checksum is checked, and then the
# installer stops: nothing is unpacked, no link is made.
#
# What it does, in order (and nothing else):
#   1. finds out which computer this is (system, processor, graphics card) so it can fetch the right archive;
#   2. downloads the Terminal archive named in the release folder's install-manifest.txt and checks its SHA-256 against it;
#   3. unpacks it into  ${XDG_DATA_HOME:-~/.local/share}/strata/terminal/<version>  (no administrator rights, nothing outside your home);
#   4. checks the release's signed feed with the Terminal it just unpacked (`strata update --check`); if that check fails, it removes
#      what it unpacked and stops;
#   5. puts a `strata` link in ~/.local/bin and prints:  Installed. Run: strata launch
#
# The engine (the part that talks to your graphics card) and the model are NOT part of this: `strata launch` fetches the engine for
# your card the first time you choose a model, from the same release folder, signed.
#
# <feed> is where the release folder is hosted: GitHub Releases of Niko1221/Strata (the "latest" release's files), built in as the default.
# Set STRATA_FEED to another folder (a URL) to use that instead, for example a local test feed:  STRATA_FEED=http://127.0.0.1:8099 sh install.sh
#
# Settings (all optional): STRATA_VERSION, STRATA_OUTPUT, STRATA_FEED, STRATA_DATA_DIR (default ~/.local/share/strata), STRATA_BIN_DIR
# (default ~/.local/bin), STRATA_INSTALL_TEST_TRUST=1 (a test feed: also fetch <feed>/test-trust.json and trust only that key for the check
# in step 4).
set -eu

say() { printf '%s\n' "$*"; }
die() { printf 'strata installer: %s\n' "$*" >&2; exit 1; }

# Arguments:  sh install.sh [version] [-o DIR]
#   version   which release to use (with or without the "v"); none means the latest
#   -o DIR    download only: save the checked archive into DIR and stop, install nothing (same as STRATA_OUTPUT)
VERSION=""
OUTPUT_DIR="${STRATA_OUTPUT:-}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o|--output) [ "$#" -ge 2 ] || die "-o/--output needs a directory, for example: sh install.sh 0.2.35 -o ~/strata-archive"
                 OUTPUT_DIR="$2"; shift 2 ;;
    --output=*)  OUTPUT_DIR="${1#--output=}"; shift ;;
    -o*)         OUTPUT_DIR="${1#-o}"; shift ;;
    -*)          die "unknown option '$1'. Usage: sh install.sh [version] [-o DIR] (DIR = download only, install nothing)" ;;
    *)           [ -z "$VERSION" ] || die "only one version can be given (got '$VERSION' and '$1')"; VERSION="$1"; shift ;;
  esac
done
VERSION="${VERSION:-${STRATA_VERSION:-}}"

# The version to install: the argument, or STRATA_VERSION; empty means the latest release.
if [ -n "$VERSION" ]; then
  case "$VERSION" in
    v[0-9]*) : ;;                              # already has the "v" a GitHub tag uses (v0.2.36)
    [0-9]*)  VERSION="v$VERSION" ;;           # "0.2.36" is accepted and gets the "v"
    *) die "'$VERSION' is not a version number. Give a released version like 0.2.36 (see https://github.com/Niko1221/Strata/releases), or nothing for the latest." ;;
  esac
fi
RELEASES=https://github.com/Niko1221/Strata/releases
if [ -n "$VERSION" ]; then
  DEFAULT_FEED="$RELEASES/download/$VERSION"  # a tag's files: releases/download/<tag>/<file>
else
  DEFAULT_FEED="$RELEASES/latest/download"    # the newest release
fi
FEED="${STRATA_FEED:-$DEFAULT_FEED}"
FEED="${FEED%/}"
DATA_DIR="${STRATA_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/strata}"
BIN_DIR="${STRATA_BIN_DIR:-$HOME/.local/bin}"

[ -n "$FEED" ] || die "this installer does not know where the Strata release folder is. Set STRATA_FEED to its address and run it again, for example: STRATA_FEED=https://example.org/strata sh install.sh"

# Everything below is one function, called on the last line: a download that stops half-way is a syntax error (nothing runs), not a half installer.
main() {
  # ---- tools
  # The network rule (strata_control/netpolicy.py): a server that does not answer is given up after 15 s and one more try, and a download stops
  # only when no data comes for 60 s (a slow line that works is never cut). A refused connection or no DNS answer fails at once.
  if command -v curl >/dev/null 2>&1; then
    fetch() { curl -fsSL --connect-timeout 15 --speed-limit 1 --speed-time 60 --retry 1 --retry-delay 2 -o "$2" "$1"; }
  elif command -v wget >/dev/null 2>&1; then
    if wget --help 2>&1 | grep -q -- '--connect-timeout'; then      # GNU wget
      fetch() { wget -q --dns-timeout=15 --connect-timeout=15 --read-timeout=60 --tries=2 --waitretry=2 -O "$2" "$1"; }
    else                                                            # BusyBox wget: one read timeout only
      fetch() { wget -q -T 60 -O "$2" "$1"; }
    fi
  else
    die "neither curl nor wget is installed, so nothing can be downloaded. Install one (for example: sudo apt install curl) and run this again."
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    sha() { sha256sum "$1" | cut -d' ' -f1; }
  elif command -v shasum >/dev/null 2>&1; then
    sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
  else
    die "no sha256sum or shasum was found, so the download cannot be checked. Install coreutils and run this again."
  fi
  command -v tar >/dev/null 2>&1 || die "tar is not installed; install it and run this again."

  # ---- 1. this computer
  os=$(uname -s); arch=$(uname -m)
  case "$os-$arch" in
    Linux-x86_64|Linux-amd64) platform=linux-x86_64 ;;
    Darwin-arm64|Darwin-aarch64) platform=macos-arm64 ;;
    Linux-aarch64|Linux-arm64) platform=linux-aarch64 ;;      # the NVIDIA DGX Spark (GB10); the note below says so for any other ARM computer
    Darwin-x86_64) die "this Mac has an Intel processor. Strata for Mac needs Apple silicon (M1 or newer), so it could not run a model here." ;;
    *) die "this computer ($os $arch) has no Strata Terminal. Supported: Linux x86_64 with an NVIDIA or AMD card, Linux ARM64 on an NVIDIA DGX Spark, macOS on Apple silicon (Windows: use install.ps1)." ;;
  esac
  # The cards, for the person to read (nothing here decides which engine is used). Every card is named, with its count when several are the
  # same ("2 x NVIDIA RTX A4000"); a name carries its maker once ("NVIDIA RTX A4000", not "NVIDIA NVIDIA RTX A4000").
  # <cards>
  with_maker() {     # $1 maker, $2 name: the name with the maker in front unless it already starts with it
    case "$2" in "$1"*) printf '%s\n' "$2" ;; *) printf '%s %s\n' "$1" "$2" ;; esac
  }
  pci_card() {       # $1 an lspci line after the class (maker, chip, [product], (rev xx)): a plain name; nothing for a maker that is not ours
    s=$(printf '%s' "$1" | sed -e 's/ *(rev [0-9A-Fa-f]*)//' -e 's/^ *//' -e 's/ *$//')
    case "$s" in
      "Advanced Micro Devices, Inc. [AMD/ATI]"*) maker=AMD; rest=${s#"Advanced Micro Devices, Inc. [AMD/ATI]"} ;;
      "NVIDIA Corporation"*) maker=NVIDIA; rest=${s#"NVIDIA Corporation"} ;;
      "Intel Corporation"*) maker=Intel; rest=${s#"Intel Corporation"} ;;
      *) return 0 ;;
    esac
    rest=$(printf '%s' "$rest" | sed 's/^ *//')
    case "$rest" in
      "Device "*)    # a pciutils that does not know the id yet (a new card): the ids Strata's engines cover are named here
        id=$(printf '%s' "${rest#Device }" | tr 'A-F' 'a-f' | cut -c1-4)
        case "$maker:$id" in
          AMD:7550) printf '%s\n' "AMD Radeon RX 9070 series" ;;
          AMD:7551) printf '%s\n' "AMD Radeon AI PRO R9700" ;;
          AMD:7590) printf '%s\n' "AMD Radeon RX 9060 XT" ;;
          AMD:1586) printf '%s\n' "AMD Radeon 8060S (Strix Halo)" ;;
          AMD:150e) printf '%s\n' "AMD Radeon 890M / 880M (Strix Point)" ;;
          AMD:15bf|AMD:15c8|AMD:1900|AMD:1901) printf '%s\n' "AMD Radeon 780M" ;;
          *) printf '%s\n' "$maker graphics card (PCI device $id)" ;;
        esac ;;
      *"["*"]"*)     # the product name in brackets ("Navi 48 [Radeon RX 9070/9070 XT]", "DG2 [Arc A750]") is the name a person knows
        with_maker "$maker" "$(printf '%s' "$rest" | sed 's/^[^[]*\[\(.*\)\]$/\1/')" ;;
      *) with_maker "$maker" "$rest" ;;
    esac
  }
  list_cards() {     # stdin: one card name per line; stdout: "A, 2 x B"
    awk 'NF { c[$0]++; if (!($0 in o)) { o[$0] = ++n; k[n] = $0 } } END { for (i = 1; i <= n; i++) printf "%s%s%s", (i > 1 ? ", " : ""), (c[k[i]] > 1 ? c[k[i]] " x " : ""), k[i]; printf "\n" }'
  }
  # </cards>
  gpu=""
  if command -v nvidia-smi >/dev/null 2>&1; then
    # only a clean answer is a card name: a driver that is not loaded prints an error sentence (on stdout, exit status 9)
    names=$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null) || names=""
    case "$names" in *[Ff]ailed*|*NVIDIA-SMI*|*"couldn't communicate"*|*"No devices"*) names="" ;; esac
    if [ -n "$names" ]; then
      gpu=$(printf '%s\n' "$names" | sed 's/^ *//; s/ *$//' | while IFS= read -r n; do if [ -n "$n" ]; then with_maker NVIDIA "$n"; fi; done | list_cards)
    fi
  fi
  if [ -z "$gpu" ] && [ "$os" = Linux ] && command -v lspci >/dev/null 2>&1; then
    # the PCI class decides, not a word anywhere in the line (an SSD sold as "3D NAND" is not a graphics card); only NVIDIA, AMD and Intel
    # cards are named (a server board's ASPEED management chip is not a card to run a model on)
    gpu=$(lspci 2>/dev/null | grep -iE '^[^ ]+ (vga compatible controller|3d controller|display controller)[^:]*:' | sed 's/^[^ ]* [^:]*: *//' \
          | while IFS= read -r line; do pci_card "$line"; done | list_cards || true)
  fi
  if [ -z "$gpu" ] && [ "$os" = Darwin ]; then
    gpu=$(system_profiler SPDisplaysDataType 2>/dev/null | sed -n 's/^ *Chipset Model: //p' | head -1 || true)
  fi
  say "Strata Terminal installer"
  say "  This computer: $os $arch ($platform)${gpu:+, graphics: $gpu}"
  if [ "$platform" = linux-aarch64 ]; then      # recommend, never force: the Terminal installs on any ARM Linux, its engine is for one machine
    case "$gpu" in
      *GB10*) ;;
      *) say "  Note: Strata's engine for ARM Linux is built and tested on the NVIDIA DGX Spark (GB10) only. This computer reports ${gpu:-no NVIDIA graphics}: the Terminal installs, but 'strata launch' may find no engine for it." ;;
    esac
  fi
  say "  Release folder: $FEED"

  # ---- 2. download and check
  work=$(mktemp -d "${TMPDIR:-/tmp}/strata-install.XXXXXX") || die "cannot make a temporary folder"
  trap 'rm -rf "$work"' EXIT INT TERM
  host=$(printf '%s' "$FEED" | sed -n 's#^[A-Za-z][A-Za-z0-9+.-]*://\([^/:]*\).*#\1#p')
  host=${host:-$FEED}
  if ! fetch "$FEED/install-manifest.txt" "$work/manifest.txt"; then
    if [ -n "$VERSION" ]; then
      die "could not read the install manifest of $VERSION from $host. Check that the version exists at https://github.com/Niko1221/Strata/releases (a version number like 0.2.36, with or without 'v'), or that the computer is online. Nothing was installed."
    fi
    die "$host did not answer (or this computer is offline), so the installer could not start. Check that this computer can open https://$host, then run the same line again. Nothing was installed."
  fi
  line=$(awk -v p="$platform" '{ sub(/\r$/, "") } $1 == p { print; exit }' "$work/manifest.txt")   # a manifest saved with CRLF line ends reads the same
  [ -n "$line" ] || die "this release has no Terminal for $platform."
  set -- $line
  version=$2; rel=$3; want=$4
  # note: $version is the control package's own version (e.g. 0.1.85 for release v0.2.35), not the release tag; the tag was already
  # proven to exist by the manifest download above (a tag that does not exist answers 404 and the installer stops).
  say "  Terminal $version from release ${VERSION:-latest} ($(( ${5:-0} / 1048576 )) MB)"
  say "Downloading…"
  fetch "$FEED/$rel" "$work/terminal.tar.gz" || die "the download stopped: $host did not answer, or no data came for 60 seconds. Run the same line again; nothing was installed."
  got=$(sha "$work/terminal.tar.gz")
  [ "$got" = "$want" ] || die "the download does not match the release's checksum (got $got, wanted $want). It was not installed; try again, and if it repeats the release folder is damaged."
  say "  Checksum ok."

  # ---- download only: keep the checked archive in OUTPUT_DIR and stop (no unpacking, no install, no link)
  if [ -n "$OUTPUT_DIR" ]; then
    mkdir -p "$OUTPUT_DIR" || die "the output folder $OUTPUT_DIR could not be made. Nothing was installed."
    if [ -e "$OUTPUT_DIR/$rel" ] || [ -L "$OUTPUT_DIR/$rel" ]; then
      die "$OUTPUT_DIR/$rel already exists. Remove it, or give another folder with -o. Nothing was installed."
    fi
    mv "$work/terminal.tar.gz" "$OUTPUT_DIR/$rel" || die "the archive could not be moved into $OUTPUT_DIR. Nothing was installed."
    say "Downloaded $OUTPUT_DIR/$rel (not installed)."
    return 0
  fi

  # ---- 3. unpack
  dest="$DATA_DIR/terminal/$version"
  mkdir -p "$DATA_DIR/terminal" "$BIN_DIR"
  rm -rf "$dest.incoming"; mkdir -p "$dest.incoming"
  tar -xzf "$work/terminal.tar.gz" -C "$dest.incoming" || die "the archive could not be unpacked (is the disk full?). Nothing was installed."
  if [ ! -f "$dest.incoming/bin/strata" ]; then                  # an archive with one top folder (a terminal archive instead of the feed's control package)
    inner=$(ls -d "$dest.incoming"/*/ 2>/dev/null | head -1)
    if [ -n "$inner" ] && [ -f "${inner}bin/strata" ]; then
      mv "${inner%/}" "$dest.inner" && rm -rf "$dest.incoming" && mv "$dest.inner" "$dest.incoming"
    fi
  fi
  [ -f "$dest.incoming/bin/strata" ] || { rm -rf "$dest.incoming"; die "the archive does not look like a Strata Terminal (no bin/strata). Nothing was installed."; }
  chmod +x "$dest.incoming/bin/strata" 2>/dev/null || true

  # ---- 4. the signed feed, checked with the Terminal just unpacked
  if [ "${STRATA_INSTALL_TEST_TRUST:-}" = 1 ]; then
    fetch "$FEED/test-trust.json" "$work/test-trust.json" || { rm -rf "$dest.incoming"; die "the test feed has no test-trust.json"; }
    STRATA_UPDATE_TRUSTED_KEYS="$work/test-trust.json"; export STRATA_UPDATE_TRUSTED_KEYS
  fi
  say "Checking the release's signature…"
  if ! "$dest.incoming/bin/strata" update --check --no-engine --feed "$FEED" >"$work/check.txt" 2>&1; then
    sed -e 's/^/    /' "$work/check.txt" >&2
    rm -rf "$dest.incoming"
    die "the release folder's signed feed could not be verified, so nothing was installed. The reason is printed above; if it names a newer feed already accepted here, use the newest release folder, or follow the step it gives. If you trust this source and see no such reason, ask its owner to publish a signed feed."
  fi
  say "  Signature ok."

  # ---- 5. in place
  rm -rf "$dest"
  mv "$dest.incoming" "$dest"
  ln -sfn "$dest" "$DATA_DIR/terminal/current"
  # #9456: a `strata` in the bin folder that is not Strata's own link (another program of that name, a folder, a link elsewhere) is kept:
  # it is moved aside with a note, never overwritten. Strata's link from an earlier install (any data folder) is simply replaced.
  link="$BIN_DIR/strata"
  if [ -e "$link" ] || [ -L "$link" ]; then
    case "$(readlink "$link" 2>/dev/null || true)" in
      */terminal/current/bin/strata) ;;
      *) kept="$link.before-strata"; n=1
         while [ -e "$kept" ] || [ -L "$kept" ]; do n=$((n + 1)); kept="$link.before-strata-$n"; done
         mv "$link" "$kept" || die "$link is not Strata's and could not be moved aside. Move it yourself, or set STRATA_BIN_DIR to put Strata's link in another folder."
         say "Note: $link was another program, not Strata's link. It is kept as $kept." ;;
    esac
  fi
  ln -sfn "$DATA_DIR/terminal/current/bin/strata" "$link"
  case ":$PATH:" in
    *":$BIN_DIR:"*) say "Installed. Run: strata launch" ;;
    *) say "Installed. Run: $BIN_DIR/strata launch"
       say "  (To type just 'strata', add this line to your shell profile: export PATH=\"$BIN_DIR:\$PATH\")" ;;
  esac
}

main "$@"
