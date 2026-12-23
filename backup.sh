#!/bin/sh
# Strata Terminal: back up the installed Terminal and its components.
#
#     sh backup.sh
#     sh backup.sh -o ~/strata-backups     (or: STRATA_BACKUP_DIR=~/strata-backups sh backup.sh)
#
# What it backs up, in one .tar.gz archive:
#   - the active Terminal release (terminal/current -> terminal/<version>)
#   - every installed component: engines, model-shape engines, Control and the updater's state
#     (the components folder, without an interrupted update's .s staging folder)
#   - the Terminal launcher at ~/.local/bin/strata (as bin/strata: link or file)
#
# Not included: models, chats, profiles/settings or logs. Those live outside the install and can be
# large; copy the model folders you chose separately if you need them.
#
# The archive also contains backup-manifest.txt with the original paths and component list, and a
# .sha256 file is written beside the archive when sha256sum or shasum is available.
#
# Settings (all optional):
#   STRATA_BACKUP_DIR      output folder (default: the current folder); same as -o DIR
#   STRATA_DATA_DIR        Terminal data folder (default: ${XDG_DATA_HOME:-~/.local/share}/strata)
#   STRATA_COMPONENTS_DIR  components folder (default: <XDG_DATA_HOME>/strata/components)
#   STRATA_BIN_DIR         launcher folder (default: ~/.local/bin)
set -eu

say() { printf '%s\n' "$*"; }
warn() { printf 'strata backup: %s\n' "$*" >&2; }
die() { printf 'strata backup: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: sh backup.sh [-o DIR]

Back up the installed Strata Terminal and its components into DIR as
strata-backup-<version>-<timestamp>.tar.gz (default DIR: current folder).

  -o, --output DIR   folder to write the archive into (same as STRATA_BACKUP_DIR)
  -h, --help         show this help

Honours STRATA_DATA_DIR, STRATA_COMPONENTS_DIR and STRATA_BIN_DIR when Strata is installed elsewhere.
EOF
}

OUTPUT_DIR="${STRATA_BACKUP_DIR:-}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o|--output)
      [ "$#" -ge 2 ] || die "-o/--output needs a directory, for example: sh backup.sh -o ~/strata-backups"
      OUTPUT_DIR="$2"; shift 2 ;;
    --output=*) OUTPUT_DIR="${1#--output=}"; shift ;;
    -o*)        OUTPUT_DIR="${1#-o}"; shift ;;
    -h|--help)  usage; exit 0 ;;
    -*)         die "unknown option '$1'. Usage: sh backup.sh [-o DIR] (or --help)" ;;
    *)          die "unexpected argument '$1'. Usage: sh backup.sh [-o DIR] (or --help)" ;;
  esac
done
[ -n "$OUTPUT_DIR" ] || OUTPUT_DIR="."

XDG_DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
DATA_DIR="${STRATA_DATA_DIR:-$XDG_DATA/strata}"
TERMINAL_DIR="$DATA_DIR/terminal"
BIN_DIR="${STRATA_BIN_DIR:-$HOME/.local/bin}"
BIN_FILE="$BIN_DIR/strata"
# The Terminal's updater resolves components from STRATA_COMPONENTS_DIR, otherwise
# $XDG_DATA_HOME/strata/components. Fall back to <data>/components when only that one exists.
COMPONENTS_DIR="${STRATA_COMPONENTS_DIR:-$XDG_DATA/strata/components}"
if [ -z "${STRATA_COMPONENTS_DIR:-}" ] && [ ! -d "$COMPONENTS_DIR" ] && [ -d "$DATA_DIR/components" ]; then
  COMPONENTS_DIR="$DATA_DIR/components"
fi

command -v tar >/dev/null 2>&1 || die "tar is not installed; install it and run this again."
command -v mktemp >/dev/null 2>&1 || die "mktemp is not installed; install coreutils and run this again."

# ---- find the active Terminal and the components folder
TERM_VERSION=""
TERM_SRC=""
if [ -L "$TERMINAL_DIR/current" ]; then
  link_target=$(readlink "$TERMINAL_DIR/current" 2>/dev/null || true)
  candidate=${link_target%/}
  candidate=${candidate##*/}
  if [ -n "$candidate" ] && [ -d "$TERMINAL_DIR/$candidate" ]; then
    TERM_VERSION="$candidate"
    TERM_SRC="$TERMINAL_DIR/$candidate"
  fi
elif [ -d "$TERMINAL_DIR/current" ]; then
  # An older/manual layout where current is a real folder rather than the installer's link.
  TERM_VERSION="current"
  TERM_SRC="$TERMINAL_DIR/current"
fi
if [ -z "$TERM_VERSION" ] && [ -d "$TERMINAL_DIR" ]; then
  # No usable current link: pick the newest-looking installed version directory that has bin/strata.
  best=""
  for d in "$TERMINAL_DIR"/*; do
    [ -d "$d" ] || continue
    case "${d##*/}" in current) continue ;; esac
    [ -f "$d/bin/strata" ] || continue
    if [ -z "$best" ] || [ "$d" -nt "$best" ]; then best="$d"; fi
  done
  if [ -n "$best" ]; then
    TERM_VERSION=${best##*/}
    TERM_SRC="$best"
  fi
fi

HAS_COMPONENTS=no
if [ -d "$COMPONENTS_DIR" ]; then
  COMPONENTS_DIR=$(cd "$COMPONENTS_DIR" && pwd -P)
  HAS_COMPONENTS=yes
fi
HAS_BIN=no
BIN_KIND=""
BIN_LINK_TARGET=""
if [ -L "$BIN_FILE" ]; then
  HAS_BIN=yes
  BIN_KIND=symlink
  BIN_LINK_TARGET=$(readlink "$BIN_FILE" 2>/dev/null || true)
elif [ -f "$BIN_FILE" ]; then
  HAS_BIN=yes
  BIN_KIND=file
fi
[ -n "$TERM_VERSION" ] || TERM_SRC=""
[ -n "$TERM_SRC" ] || warn "no installed Terminal found in $TERMINAL_DIR"
if [ "$HAS_COMPONENTS" = no ]; then
  warn "no components folder found at $COMPONENTS_DIR"
fi
if [ "$HAS_BIN" = no ]; then
  warn "no Terminal launcher found at $BIN_FILE"
fi
if [ -z "$TERM_VERSION" ] && [ "$HAS_COMPONENTS" = no ] && [ "$HAS_BIN" = no ]; then
  die "no installed Strata found (looked in $TERMINAL_DIR, $COMPONENTS_DIR and $BIN_FILE). Set STRATA_DATA_DIR, STRATA_COMPONENTS_DIR or STRATA_BIN_DIR if it is installed elsewhere."
fi

# ---- prepare the output and a small workspace for the manifest/current link
mkdir -p "$OUTPUT_DIR" || die "the output folder $OUTPUT_DIR could not be made."
stamp=$(date -u +%Y%m%d-%H%M%S)
if [ -n "$TERM_VERSION" ]; then
  name="strata-backup-${TERM_VERSION}-${stamp}.tar.gz"
else
  name="strata-backup-${stamp}.tar.gz"
fi
archive="$OUTPUT_DIR/$name"
if [ -e "$archive" ] || [ -L "$archive" ]; then
  die "$archive already exists. Remove it, or give another folder with -o."
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/strata-backup.XXXXXX") || die "cannot make a temporary folder"
tmp_archive="$OUTPUT_DIR/.$name.tmp.$$"
cleanup() {
  rm -rf "$work"
  [ -z "$tmp_archive" ] || rm -f "$tmp_archive"
}
trap cleanup EXIT INT TERM

# Manifest: plain text so it can be read without tools even after restoring elsewhere.
{
  printf 'format=1\n'
  printf 'created_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf 'host=%s\n' "$(uname -n 2>/dev/null || hostname 2>/dev/null || true)"
  printf 'strata_data_dir=%s\n' "$DATA_DIR"
  printf 'terminal_dir=%s\n' "$TERMINAL_DIR"
  printf 'terminal_version=%s\n' "${TERM_VERSION:-}"
  printf 'terminal_included=%s\n' "$([ -n "$TERM_VERSION" ] && printf yes || printf no)"
  printf 'bin_path=%s\n' "$BIN_FILE"
  printf 'bin_included=%s\n' "$HAS_BIN"
  printf 'bin_kind=%s\n' "$BIN_KIND"
  if [ "$BIN_KIND" = symlink ]; then
    printf 'bin_link_target=%s\n' "$BIN_LINK_TARGET"
  fi
  printf 'components_dir=%s\n' "$COMPONENTS_DIR"
  printf 'components_included=%s\n' "$HAS_COMPONENTS"
  if [ "$HAS_COMPONENTS" = yes ]; then
    for d in "$COMPONENTS_DIR"/engine/*; do
      [ -d "$d" ] || continue
      printf 'component=engine/%s\n' "${d##*/}"
    done
    for d in "$COMPONENTS_DIR"/shapes/*/engine/*; do
      [ -d "$d" ] || continue
      rel=${d#"$COMPONENTS_DIR"/}
      printf 'component=%s\n' "$rel"
    done
    for d in "$COMPONENTS_DIR"/control/*; do
      [ -d "$d" ] || continue
      rel=${d#"$COMPONENTS_DIR"/}
      printf 'component=%s\n' "$rel"
    done
  fi
} > "$work/backup-manifest.txt"

# Tar arguments: put the manifest at the archive root, then the active Terminal and components.
set -- -czf "$tmp_archive"
if [ "$HAS_COMPONENTS" = yes ]; then
  comp_parent=$(dirname "$COMPONENTS_DIR")
  comp_base=$(basename "$COMPONENTS_DIR")
  set -- "$@" --exclude="$comp_base/.s" --exclude="$comp_base/.s/*" \
               --exclude="$comp_base/.updates/update.lock"
fi
set -- "$@" -C "$work" backup-manifest.txt
if [ "$HAS_BIN" = yes ]; then
  mkdir -p "$work/bin"
  if [ "$BIN_KIND" = symlink ]; then
    ln -s "$BIN_LINK_TARGET" "$work/bin/strata"
  else
    cp -p "$BIN_FILE" "$work/bin/strata"
  fi
  set -- "$@" -C "$work" bin
fi
if [ -n "$TERM_VERSION" ]; then
  if [ "$TERM_VERSION" = current ] && [ ! -L "$TERMINAL_DIR/current" ]; then
    # current is a real folder: archive it as terminal/<version> is not known, keep terminal/current.
    set -- "$@" -C "$DATA_DIR" terminal/current
  else
    # Archive current as a relative link so the backup can be extracted to another data folder.
    mkdir -p "$work/terminal"
    ln -s "$TERM_VERSION" "$work/terminal/current"
    set -- "$@" -C "$DATA_DIR" "terminal/$TERM_VERSION" -C "$work" terminal/current
  fi
fi
if [ "$HAS_COMPONENTS" = yes ]; then
  set -- "$@" -C "$comp_parent" "$comp_base"
fi

say "Strata Terminal backup"
if [ -n "$TERM_VERSION" ]; then
  say "  Terminal:   $TERM_VERSION ($TERM_SRC)"
else
  say "  Terminal:   (not found, skipped)"
fi
if [ "$HAS_BIN" = yes ]; then
  if [ "$BIN_KIND" = symlink ]; then
    say "  Launcher:   $BIN_FILE -> $BIN_LINK_TARGET"
  else
    say "  Launcher:   $BIN_FILE"
  fi
else
  say "  Launcher:   (not found, skipped)"
fi
if [ "$HAS_COMPONENTS" = yes ]; then
  say "  Components: $COMPONENTS_DIR"
else
  say "  Components: (not found, skipped)"
fi
say "Writing $archive ..."
if ! tar "$@" 2>"$work/tar.err"; then
  sed 's/^/    /' "$work/tar.err" >&2
  die "the backup archive could not be created. Nothing usable was written."
fi
mv "$tmp_archive" "$archive" || die "the archive could not be moved into $OUTPUT_DIR."
tmp_archive=""

sum=""
if command -v sha256sum >/dev/null 2>&1; then
  sum=$(sha256sum "$archive" | cut -d' ' -f1)
elif command -v shasum >/dev/null 2>&1; then
  sum=$(shasum -a 256 "$archive" | cut -d' ' -f1)
fi
if [ -n "$sum" ]; then
  printf '%s  %s\n' "$sum" "$name" > "$archive.sha256"
  say "  SHA-256:    $sum"
fi
say "Backed up: $archive (not restored; extract it into the Strata data folder)."
