#!/bin/sh
# Strata Terminal: restore a backup made by backup.sh into its place.
#
#     sh restore.sh strata-backup-0.1.85-20261223-055025.tar.gz
#     sh restore.sh strata-backup-0.1.85-20261223-055025.tar.gz --data-dir /new/place
#
# What it restores:
#   - the Terminal release (terminal/<version>) and the relative terminal/current link
#   - the components folder (engines, model-shape engines, Control and updater state)
#   - the launcher (~/.local/bin/strata), recreated as its original link or regular file
#
# The archive's backup-manifest.txt is checked first and the archive is verified against the
# .sha256 file written beside it when one is present. Existing files are kept as
# <name>.before-restore-<timestamp> instead of being deleted.
#
# By default everything goes back to the paths recorded in the backup manifest. Set one of these
# to restore somewhere else:
#   STRATA_DATA_DIR, STRATA_COMPONENTS_DIR, STRATA_BIN_DIR (or --data-dir, --components-dir, --bin-dir)
#
# Models, chats, profiles/settings and logs are not part of the backup and are not changed.
set -eu

say() { printf '%s\n' "$*"; }
warn() { printf 'strata restore: %s\n' "$*" >&2; }
die() { printf 'strata restore: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: sh restore.sh ARCHIVE [-o DIR]

Restore the Terminal, components and launcher saved by backup.sh.
ARCHIVE is the .tar.gz written by backup.sh.

  -i, --input FILE        backup archive to restore (same as the first argument)
  -o, --output DIR        restore the data folder (Terminal + components) into DIR
      --data-dir DIR      same as -o
      --components-dir DIR  put the components folder at DIR
      --bin-dir DIR       put the strata launcher in DIR
  -h, --help              show this help

Without path options, the original paths recorded in the backup are used. The environment
variables STRATA_DATA_DIR, STRATA_COMPONENTS_DIR and STRATA_BIN_DIR work the same way.
EOF
}

ARCHIVE=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -i|--input)
      [ "$#" -ge 2 ] || die "-i/--input needs a backup archive"
      ARCHIVE="$2"; shift 2 ;;
    --input=*) ARCHIVE="${1#--input=}"; shift ;;
    -o|--output|--data-dir)
      [ "$#" -ge 2 ] || die "$1 needs a directory"
      OVERRIDE_DATA_DIR="$2"; shift 2 ;;
    --output=*|--data-dir=*)
      OVERRIDE_DATA_DIR="${1#*=}"; shift ;;
    --components-dir)
      [ "$#" -ge 2 ] || die "--components-dir needs a directory"
      OVERRIDE_COMPONENTS_DIR="$2"; shift 2 ;;
    --components-dir=*) OVERRIDE_COMPONENTS_DIR="${1#--components-dir=}"; shift ;;
    --bin-dir)
      [ "$#" -ge 2 ] || die "--bin-dir needs a directory"
      OVERRIDE_BIN_DIR="$2"; shift 2 ;;
    --bin-dir=*) OVERRIDE_BIN_DIR="${1#--bin-dir=}"; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown option '$1'. Usage: sh restore.sh ARCHIVE [-o DIR] (or --help)" ;;
    *)
      [ -z "$ARCHIVE" ] || die "only one backup archive can be given (got '$ARCHIVE' and '$1')"
      ARCHIVE="$1"; shift ;;
  esac
done

[ -n "$ARCHIVE" ] || { usage >&2; die "a backup archive is required, for example: sh restore.sh strata-backup-0.1.85-20261223-055025.tar.gz"; }
[ -f "$ARCHIVE" ] || die "backup archive not found: $ARCHIVE"
[ -r "$ARCHIVE" ] || die "backup archive is not readable: $ARCHIVE"

command -v tar >/dev/null 2>&1 || die "tar is not installed; install it and run this again."
command -v mktemp >/dev/null 2>&1 || die "mktemp is not installed; install coreutils and run this again."

# ---- verify the archive checksum when backup.sh left a .sha256 beside it
if [ -f "$ARCHIVE.sha256" ]; then
  actual=""
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$ARCHIVE" | cut -d' ' -f1)
  elif command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 "$ARCHIVE" | cut -d' ' -f1)
  else
    warn "no sha256sum or shasum was found, so $ARCHIVE.sha256 could not be checked"
  fi
  if [ -n "$actual" ]; then
    expected=$(awk 'NR == 1 { print $1 }' "$ARCHIVE.sha256")
    [ -n "$expected" ] || die "the checksum file $ARCHIVE.sha256 is empty or malformed. Nothing was restored."
    [ "$actual" = "$expected" ] || die "the archive does not match $ARCHIVE.sha256 (got $actual, wanted $expected). Nothing was restored."
    say "  Checksum ok."
  fi
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/strata-restore.XXXXXX") || die "cannot make a temporary folder"
stage=""
cleanup() {
  rm -rf "$work"
  [ -z "$stage" ] || rm -rf "$stage"
}
trap cleanup EXIT INT TERM

# ---- check archive member names before extracting anything
members="$work/members.txt"
if ! tar -tzf "$ARCHIVE" > "$members" 2>"$work/tar.err"; then
  sed 's/^/    /' "$work/tar.err" >&2
  die "the archive could not be read. Nothing was restored."
fi
if ! awk '
  {
    name = $0
    if (name == "") next
    if (name ~ /^\//) { print "absolute path: " name; bad = 1; exit }
    n = name
    sub(/\/+$/, "", n)
    if (n == "") next
    count = split(n, parts, "/")
    for (i = 1; i <= count; i++) {
      if (parts[i] == "..") { print "path contains ..: " name; bad = 1; exit }
    }
  }
  END { exit bad ? 1 : 0 }
' "$members"; then
  die "the archive contains unsafe member paths. Nothing was restored."
fi

# ---- read the manifest (it is at the archive root)
if ! tar -xOzf "$ARCHIVE" backup-manifest.txt > "$work/manifest.txt" 2>/dev/null; then
  die "the archive has no backup-manifest.txt, so it is not a backup.sh archive. Nothing was restored."
fi
MANIFEST_FORMAT=""
MANIFEST_DATA_DIR=""
MANIFEST_TERMINAL_DIR=""
MANIFEST_TERMINAL_VERSION=""
MANIFEST_TERMINAL_INCLUDED=""
MANIFEST_BIN_PATH=""
MANIFEST_BIN_INCLUDED=""
MANIFEST_BIN_KIND=""
MANIFEST_BIN_LINK_TARGET=""
MANIFEST_COMPONENTS_DIR=""
MANIFEST_COMPONENTS_INCLUDED=""
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    *=*) key=${line%%=*}; value=${line#*=} ;;
    *) continue ;;
  esac
  case "$key" in
    format)                  MANIFEST_FORMAT="$value" ;;
    strata_data_dir)         MANIFEST_DATA_DIR="$value" ;;
    terminal_dir)            MANIFEST_TERMINAL_DIR="$value" ;;
    terminal_version)        MANIFEST_TERMINAL_VERSION="$value" ;;
    terminal_included)       MANIFEST_TERMINAL_INCLUDED="$value" ;;
    bin_path)                MANIFEST_BIN_PATH="$value" ;;
    bin_included)            MANIFEST_BIN_INCLUDED="$value" ;;
    bin_kind)                MANIFEST_BIN_KIND="$value" ;;
    bin_link_target)         MANIFEST_BIN_LINK_TARGET="$value" ;;
    components_dir)          MANIFEST_COMPONENTS_DIR="$value" ;;
    components_included)     MANIFEST_COMPONENTS_INCLUDED="$value" ;;
  esac
done < "$work/manifest.txt"
[ "$MANIFEST_FORMAT" = 1 ] || die "unsupported backup manifest format '${MANIFEST_FORMAT:-}'. Nothing was restored."

# ---- resolve where each part goes (explicit override, else the manifest's original place)
DEFAULT_XDG_DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
DATA_OVERRIDDEN=no
if [ -n "${OVERRIDE_DATA_DIR:-}" ]; then RESTORE_DATA_DIR="$OVERRIDE_DATA_DIR"; DATA_OVERRIDDEN=yes
elif [ -n "${STRATA_DATA_DIR:-}" ]; then RESTORE_DATA_DIR="$STRATA_DATA_DIR"; DATA_OVERRIDDEN=yes
elif [ -n "$MANIFEST_DATA_DIR" ]; then RESTORE_DATA_DIR="$MANIFEST_DATA_DIR"
else RESTORE_DATA_DIR="$DEFAULT_XDG_DATA/strata"
fi
RESTORE_TERMINAL_DIR="$RESTORE_DATA_DIR/terminal"

if [ -n "${OVERRIDE_COMPONENTS_DIR:-}" ]; then RESTORE_COMPONENTS_DIR="$OVERRIDE_COMPONENTS_DIR"
elif [ -n "${STRATA_COMPONENTS_DIR:-}" ]; then RESTORE_COMPONENTS_DIR="$STRATA_COMPONENTS_DIR"
elif [ -n "$MANIFEST_COMPONENTS_DIR" ]; then
  # Moving the data folder moves the components folder with it when the backup used the
  # usual <data>/components layout; a separate --components-dir or STRATA_COMPONENTS_DIR wins.
  if [ "$DATA_OVERRIDDEN" = yes ] && [ -n "$MANIFEST_DATA_DIR" ] \
     && [ "$MANIFEST_COMPONENTS_DIR" = "$MANIFEST_DATA_DIR/components" ]; then
    RESTORE_COMPONENTS_DIR="$RESTORE_DATA_DIR/components"
  else
    RESTORE_COMPONENTS_DIR="$MANIFEST_COMPONENTS_DIR"
  fi
else RESTORE_COMPONENTS_DIR="$DEFAULT_XDG_DATA/strata/components"
fi
RESTORE_COMPONENTS_DIR="${RESTORE_COMPONENTS_DIR%/}"
[ -n "$RESTORE_COMPONENTS_DIR" ] || die "the components folder cannot be the filesystem root."

if [ -n "${OVERRIDE_BIN_DIR:-}" ]; then RESTORE_BIN_PATH="$OVERRIDE_BIN_DIR/strata"
elif [ -n "${STRATA_BIN_DIR:-}" ]; then RESTORE_BIN_PATH="$STRATA_BIN_DIR/strata"
elif [ -n "$MANIFEST_BIN_PATH" ]; then RESTORE_BIN_PATH="$MANIFEST_BIN_PATH"
else RESTORE_BIN_PATH="$HOME/.local/bin/strata"
fi

# The archive names the components folder by its basename (normally "components").
COMP_ARCHIVE_BASE=""
if [ "$MANIFEST_COMPONENTS_INCLUDED" = yes ]; then
  [ -n "$MANIFEST_COMPONENTS_DIR" ] || die "the manifest says components are included but has no components_dir. Nothing was restored."
  comp_path="${MANIFEST_COMPONENTS_DIR%/}"
  COMP_ARCHIVE_BASE="${comp_path##*/}"
  case "$COMP_ARCHIVE_BASE" in
    ""|.|..|*/*) die "the manifest has an invalid components_dir '$MANIFEST_COMPONENTS_DIR'. Nothing was restored." ;;
  esac
fi

# ---- make sure every member belongs to the parts the manifest says are present
while IFS= read -r member; do
  [ -n "$member" ] || continue
  case "$member" in
    backup-manifest.txt) ;;
    terminal|terminal/*)
      [ "$MANIFEST_TERMINAL_INCLUDED" = yes ] || die "the archive contains Terminal files but the manifest says they are not included. Nothing was restored." ;;
    bin|bin/*)
      [ "$MANIFEST_BIN_INCLUDED" = yes ] || die "the archive contains launcher files but the manifest says they are not included. Nothing was restored." ;;
    *)
      if [ "$MANIFEST_COMPONENTS_INCLUDED" = yes ]; then
        case "$member" in
          "$COMP_ARCHIVE_BASE"|"$COMP_ARCHIVE_BASE"/*) continue ;;
        esac
      fi
      die "unexpected member in archive: $member. Nothing was restored." ;;
  esac
done < "$members"

if [ "$MANIFEST_TERMINAL_INCLUDED" = yes ]; then
  case "$MANIFEST_TERMINAL_VERSION" in
    ""|.|..|*/*) die "the manifest has an invalid terminal version '$MANIFEST_TERMINAL_VERSION'. Nothing was restored." ;;
  esac
fi

# ---- extract into a staging folder (inside the data folder when possible, for same-disk moves)
mkdir -p "$RESTORE_DATA_DIR" || die "the data folder $RESTORE_DATA_DIR could not be made. Nothing was restored."
stage=$(mktemp -d "$RESTORE_DATA_DIR/.strata-restore.XXXXXX" 2>/dev/null || mktemp -d "${TMPDIR:-/tmp}/strata-restore.XXXXXX") \
  || die "cannot make a staging folder for the restore. Nothing was restored."
if ! tar -xzf "$ARCHIVE" -C "$stage" 2>"$work/tar.err"; then
  sed 's/^/    /' "$work/tar.err" >&2
  die "the archive could not be extracted. Nothing was restored."
fi

if [ "$MANIFEST_TERMINAL_INCLUDED" = yes ]; then
  if [ "$MANIFEST_TERMINAL_VERSION" = current ] && [ -d "$stage/terminal/current" ] && [ ! -L "$stage/terminal/current" ]; then
    :
  elif [ ! -d "$stage/terminal/$MANIFEST_TERMINAL_VERSION" ]; then
    die "the archive does not contain terminal/$MANIFEST_TERMINAL_VERSION. Nothing was restored."
  fi
fi
if [ "$MANIFEST_COMPONENTS_INCLUDED" = yes ] && [ ! -d "$stage/$COMP_ARCHIVE_BASE" ]; then
  die "the archive does not contain the components folder $COMP_ARCHIVE_BASE/. Nothing was restored."
fi
if [ "$MANIFEST_BIN_INCLUDED" = yes ] && [ ! -e "$stage/bin/strata" ] && [ ! -L "$stage/bin/strata" ]; then
  die "the archive does not contain bin/strata. Nothing was restored."
fi

# ---- helpers for putting extracted items in place while keeping anything already there
stamp=$(date -u +%Y%m%d-%H%M%S)
aside_path() {
  base=$1
  candidate="$base.before-restore-$stamp"
  n=1
  while [ -e "$candidate" ] || [ -L "$candidate" ]; do
    n=$((n + 1))
    candidate="$base.before-restore-$stamp-$n"
  done
  printf '%s' "$candidate"
}
place() {
  src=$1; dst=$2
  old=""
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    old=$(aside_path "$dst")
    mv "$dst" "$old" || die "the existing $dst could not be moved aside. Nothing further was restored."
    say "  Kept existing: $old"
  fi
  if ! mv "$src" "$dst"; then
    if [ -n "$old" ]; then
      rm -rf "$dst" 2>/dev/null || true
      mv "$old" "$dst" 2>/dev/null || true
    fi
    die "could not restore $dst from the backup."
  fi
}

say "Strata Terminal restore"
say "  Archive:    $ARCHIVE"
if [ "$MANIFEST_COMPONENTS_INCLUDED" = yes ]; then
  say "  Components: $RESTORE_COMPONENTS_DIR"
fi
if [ "$MANIFEST_TERMINAL_INCLUDED" = yes ]; then
  say "  Terminal:   $RESTORE_TERMINAL_DIR"
fi
if [ "$MANIFEST_BIN_INCLUDED" = yes ]; then
  say "  Launcher:   $RESTORE_BIN_PATH"
fi

# ---- components
if [ "$MANIFEST_COMPONENTS_INCLUDED" = yes ]; then
  mkdir -p "$(dirname "$RESTORE_COMPONENTS_DIR")" || die "the parent of $RESTORE_COMPONENTS_DIR could not be made."
  place "$stage/$COMP_ARCHIVE_BASE" "$RESTORE_COMPONENTS_DIR"
fi

# ---- Terminal release and current link
if [ "$MANIFEST_TERMINAL_INCLUDED" = yes ]; then
  mkdir -p "$RESTORE_TERMINAL_DIR" || die "the Terminal folder $RESTORE_TERMINAL_DIR could not be made."
  if [ "$MANIFEST_TERMINAL_VERSION" = current ] && [ -d "$stage/terminal/current" ] && [ ! -L "$stage/terminal/current" ]; then
    place "$stage/terminal/current" "$RESTORE_TERMINAL_DIR/current"
  else
    place "$stage/terminal/$MANIFEST_TERMINAL_VERSION" "$RESTORE_TERMINAL_DIR/$MANIFEST_TERMINAL_VERSION"
    if [ -d "$RESTORE_TERMINAL_DIR/current" ] && [ ! -L "$RESTORE_TERMINAL_DIR/current" ]; then
      old=$(aside_path "$RESTORE_TERMINAL_DIR/current")
      mv "$RESTORE_TERMINAL_DIR/current" "$old" || die "the existing $RESTORE_TERMINAL_DIR/current custom folder could not be moved aside."
      say "  Kept existing: $old"
    fi
    rm -f "$RESTORE_TERMINAL_DIR/current"
    ln -s "$MANIFEST_TERMINAL_VERSION" "$RESTORE_TERMINAL_DIR/current" || die "the Terminal current link could not be created."
  fi
fi

# ---- launcher (original symlink or regular file)
if [ "$MANIFEST_BIN_INCLUDED" = yes ]; then
  mkdir -p "$(dirname "$RESTORE_BIN_PATH")" || die "the launcher folder could not be made."
  old=""
  if [ -e "$RESTORE_BIN_PATH" ] || [ -L "$RESTORE_BIN_PATH" ]; then
    old=$(aside_path "$RESTORE_BIN_PATH")
    mv "$RESTORE_BIN_PATH" "$old" || die "the existing launcher $RESTORE_BIN_PATH could not be moved aside."
    say "  Kept existing: $old"
  fi
  src="$stage/bin/strata"
  if [ -L "$src" ]; then
    link_target=$(readlink "$src" 2>/dev/null || true)
    case "$link_target" in
      */terminal/current/bin/strata)
        if [ "$MANIFEST_TERMINAL_INCLUDED" = yes ]; then
          link_target="$RESTORE_TERMINAL_DIR/current/bin/strata"
        fi ;;
    esac
    [ -n "$link_target" ] || die "the backed-up launcher link has no target."
    if ! ln -s "$link_target" "$RESTORE_BIN_PATH"; then
      [ -z "$old" ] || mv "$old" "$RESTORE_BIN_PATH" 2>/dev/null || true
      die "the launcher link $RESTORE_BIN_PATH could not be created."
    fi
  else
    if ! mv "$src" "$RESTORE_BIN_PATH"; then
      [ -z "$old" ] || mv "$old" "$RESTORE_BIN_PATH" 2>/dev/null || true
      die "the launcher $RESTORE_BIN_PATH could not be restored."
    fi
  fi
fi

# ---- final sanity check and summary
if [ "$MANIFEST_TERMINAL_INCLUDED" = yes ] && [ ! -f "$RESTORE_TERMINAL_DIR/current/bin/strata" ]; then
  die "restore finished, but $RESTORE_TERMINAL_DIR/current/bin/strata is missing. Check the archive and the paths above."
fi
if [ "$MANIFEST_COMPONENTS_INCLUDED" = yes ] && [ ! -d "$RESTORE_COMPONENTS_DIR" ]; then
  die "restore finished, but the components folder $RESTORE_COMPONENTS_DIR is missing."
fi

if [ "$MANIFEST_BIN_INCLUDED" = yes ]; then
  bin_parent=$(dirname "$RESTORE_BIN_PATH")
  case ":$PATH:" in
    *":$bin_parent:"*) say "Restored. Run: strata launch" ;;
    *) say "Restored. Run: $RESTORE_BIN_PATH launch" ;;
  esac
else
  say "Restored."
fi
