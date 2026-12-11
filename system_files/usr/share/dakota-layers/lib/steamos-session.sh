#!/usr/bin/env bash
# `ujust steamos-session`: write the display settings of the SteamOS session (Steam Big
# Picture with gamescope, GDM gear menu) into a marked block of
# ~/.config/environment.d/10-steamos-session.conf. Lines outside the block are never touched;
# a changed file keeps a timestamped backup.
#
#   steamos-session.sh [WIDTHxHEIGHT@HZ] [--show] [--reset] [--dry-run] [-h|--help]
#
# Without a mode it asks the running GNOME session (gdbus, needs a graphical session; from SSH
# or a VT pass the mode, for example 5120x2160@120).
#
# Test overrides: STEAMOS_SESSION_CONF (the file), STEAMOS_SESSION_RES (the mode instead of
# detecting it).
set -uo pipefail

# dest: the file written; src: the documented defaults; begin/end: the marker lines of the
# managed block.
dest=${STEAMOS_SESSION_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/environment.d/10-steamos-session.conf}
src=/usr/share/dakota-layers/steamos-session.conf
begin="# >>> dakota-layers: ujust steamos-session (managed lines; the command rewrites only this block, lines outside it are yours)"
end="# <<< dakota-layers: ujust steamos-session"
usage="Usage: ujust steamos-session [WIDTHxHEIGHT@HZ] [--show] [--reset] [--dry-run] [--help]"

# res: the requested mode (WIDTHxHEIGHT@HZ), empty means detect it; action: write, show or
# reset; dry: 1 writes nothing.
res=${STEAMOS_SESSION_RES:-}
action=write dry=0
for a in "$@"; do
    case "$a" in
        help | --help | -h)
            cat <<H
ujust steamos-session [WIDTHxHEIGHT@HZ] [--show] [--reset] [--dry-run]
Writes SCREEN_WIDTH, SCREEN_HEIGHT and REFRESH_RATE into a marked block of $dest, for the "SteamOS" session in the GDM gear menu.
The mode is detected from the running GNOME session; from SSH or a VT give it: ujust steamos-session 5120x2160@120
  --show      print the managed block and the file (nothing is written)
  --reset     remove the block (the file is deleted when nothing else is left in it)
  --dry-run   show what would change and write nothing
Lines outside the block are never touched; a changed file keeps a timestamped backup. Every setting is documented in $src,
for example GAMESCOPE_SESSION_SCHED=lavd (the scheduler only while the session runs; the default is skip). Output name: add OUTPUT_CONNECTOR=DP-1 yourself.
H
            exit 0
            ;;
        --show) action=show ;;
        --reset) action=reset ;;
        --dry-run) dry=1 ;;
        [0-9]*x[0-9]*@[0-9]*) res=$a ;;
        *)
            echo "Unknown argument: $a" >&2
            echo "$usage" >&2
            exit 2
            ;;
    esac
done

# block_of FILE: print the managed block (from the begin line to the end line, both included).
block_of() { awk -v b="$begin" -v e="$end" '$0 == b { p = 1 } p { print } $0 == e { p = 0 }' "$1"; }
if [ "$action" = show ]; then
    if [ -f "$dest" ] && grep -qxF "$begin" "$dest"; then
        block_of "$dest"
    else
        echo "No managed block in $dest."
    fi
    exit 0
fi

# has_b / has_e: 1 when the file has the begin / end marker line. Exactly one of the two means
# a damaged block: stop before changing anything.
has_b=0 has_e=0
if [ -f "$dest" ]; then
    grep -qxF "$begin" "$dest" && has_b=1
    grep -qxF "$end" "$dest" && has_e=1
fi
if [ "$has_b" != "$has_e" ]; then
    echo "Failed: $dest has only one of the two marker lines of the managed block; fix it by hand, nothing was changed." >&2
    exit 1
fi

# backup: keep a timestamped copy of the file before it changes (not in a dry run).
backup() {
    if [ -f "$dest" ] && [ "$dry" = 0 ]; then
        b="$dest.bak-$(date +%Y%m%d%H%M%S)"
        cp -p -- "$dest" "$b" && echo "Backup: $b"
    fi
}

# write_from TMPFILE: move the finished temporary file into place (or just show it in a dry run).
write_from() { # tmpfile
    if [ "$dry" = 1 ]; then
        echo "Dry run: would write $dest:"
        cat -- "$1"
        rm -f -- "$1"
        return 0
    fi
    mkdir -p "$(dirname "$dest")" && chmod 644 "$1" && mv -f -- "$1" "$dest" && echo "Wrote $dest"
}

# --reset: remove the managed block.
if [ "$action" = reset ]; then
    if [ "$has_b" = 0 ]; then
        echo "No managed block in $dest: nothing to do."
        exit 0
    fi
    backup
    tmp=$(mktemp "${TMPDIR:-/tmp}/steamos-session.XXXXXX") || exit 1
    # awk copies every line except those from the begin marker to the end marker.
    awk -v b="$begin" -v e="$end" '$0 == b { skip = 1; next } skip && $0 == e { skip = 0; next } skip { next } { print }' "$dest" > "$tmp"
    # Only blank and comment lines left: delete the whole file; otherwise write the rest back.
    if ! grep -qvE '^[[:space:]]*(#.*)?$' "$tmp"; then
        if [ "$dry" = 1 ]; then
            echo "Dry run: would delete $dest (nothing else in it)."
        else
            rm -f -- "$dest" "$tmp"
            echo "Removed $dest (nothing else was in it)."
        fi
        rm -f -- "$tmp"
    else
        write_from "$tmp"
    fi
    exit 0
fi

# Detect the mode of the running GNOME session when none was given: ask Mutter for the current
# display state, cut out the current mode ("WxH@R" plus its numbers, flagged is-current) and
# turn it into WIDTHxHEIGHT@HZ.
if [ -z "$res" ] && command -v gdbus >/dev/null 2>&1; then
    st=$(gdbus call --session --dest org.gnome.Mutter.DisplayConfig --object-path /org/gnome/Mutter/DisplayConfig --method org.gnome.Mutter.DisplayConfig.GetCurrentState 2>/dev/null | tr -d '\n')
    cur=$(printf '%s' "$st" | grep -oE "\('[0-9]+x[0-9]+@[0-9.]+', [0-9]+, [0-9]+, [0-9.]+, [^{]*\{[^}]*'is-current': <true>" | head -1)
    [ -z "$cur" ] || res=$(printf '%s' "$cur" | sed -E "s/^\('[0-9]+x[0-9]+@[0-9.]+', ([0-9]+), ([0-9]+), ([0-9.]+),.*/\1x\2@\3/")
fi

# The mode must look like WIDTHxHEIGHT@HZ.
if [[ ! "$res" =~ ^[0-9]+x[0-9]+@[0-9.]+$ ]]; then
    echo "Could not detect the display mode (this needs a graphical session). Give it: ujust steamos-session 5120x2160@120" >&2
    exit 1
fi

# Split into width, height and refresh rate (rounded to a whole number), then build the block.
w=${res%%x*} rest=${res#*x}; h=${rest%%@*}; hz=$(printf '%.0f' "${rest#*@}")
block=$(printf '%s\n' "$begin" "SCREEN_WIDTH=$w" "SCREEN_HEIGHT=$h" "REFRESH_RATE=$hz" "$end")
if [ "$has_b" = 1 ] && [ "$(block_of "$dest")" = "$block" ]; then
    echo "$dest already has ${w}x${h} at ${hz} Hz."
    exit 0
fi

# Compose the new file in a temporary one: replace the block in place, append it to an existing
# file (after a blank line), or start a new file with a comment line.
tmp=$(mktemp "${TMPDIR:-/tmp}/steamos-session.XXXXXX") || exit 1
blockfile=$(mktemp "${TMPDIR:-/tmp}/steamos-session.XXXXXX") || exit 1
printf '%s\n' "$block" > "$blockfile"
if [ "$has_b" = 1 ]; then
    awk -v b="$begin" -v e="$end" -v nf="$blockfile" '$0 == b { while ((getline l < nf) > 0) print l; skip = 1; next } skip && $0 == e { skip = 0; next } skip { next } { print }' "$dest" > "$tmp"
elif [ -f "$dest" ]; then
    { cat -- "$dest"; [ -z "$(tail -c1 "$dest")" ] || echo; echo; cat -- "$blockfile"; } > "$tmp"
else
    { echo "# Settings of the SteamOS session; every variable is documented in $src. Add your own lines outside the managed block."; cat -- "$blockfile"; } > "$tmp"
fi
rm -f -- "$blockfile"
backup
write_from "$tmp"
[ "$dry" = 1 ] || echo "Pick \"SteamOS\" in the GDM gear menu at the next login screen. Undo: ujust steamos-session --reset"
