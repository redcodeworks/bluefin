#!/usr/bin/env bash
# `ujust datastore`: put the datastore pod (PostgreSQL, Valkey, SeaweedFS) and the kafka pod, as rootless Quadlet user units, into the user's
# ~/.config/containers/systemd. The units ship in the image only as SOURCE files (/usr/share/dakota-layers/quadlets-src, a copy source, not a unit).
# It NEVER starts, enables, stops or pulls anything and never creates secrets: starting is the operator's step (commands are printed).
#   datastore.sh install [--dry-run] | status | remove [--dry-run] | -h|--help
# Ownership: a marker file lists `<sha256> <name>` for every file this script installed. It overwrites a file only when it is listed and unmodified,
# removes only such files, and says so for every other file it leaves alone. Paths can be moved with DATASTORE_* variables for the tests.
set -uo pipefail
src=${DATASTORE_SRC:-/usr/share/dakota-layers/quadlets-src}
dest=${DATASTORE_DEST:-${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd}
state=${DATASTORE_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/dakota-layers/datastore-installed}
usage="Usage: ujust datastore install [--dry-run] | status | remove [--dry-run] | --help"

help() {
    cat <<'H'
ujust datastore: install the rootless datastore pod (PostgreSQL, Valkey, SeaweedFS) and kafka pod as Quadlet user units.
  install [--dry-run]  copy the unit files into ~/.config/containers/systemd (the user directory wins over other Quadlet directories), then
                       `systemctl --user daemon-reload`. A file that is not yours, or that you changed, is left alone and reported.
  status               which files are installed, unchanged or modified, and the state of datastore-pod.service and kafka-pod.service
  remove [--dry-run]   delete only the files this recipe installed and did not see modified; never touches other files, data volumes or secrets
It never starts, enables or pulls anything and creates no secrets (the units read podman secrets by name: postgresql-password, valkey-password,
seaweedfs-s3-config). Start with: systemctl --user start datastore-pod.service   and   systemctl --user start kafka-pod.service
Data lives in the podman volumes postgresql-data, valkey-data, seaweed-data and kafka-data; removing the units keeps them.
H
}

sha() { sha256sum -- "$1" | cut -d' ' -f1; }
recorded() { [ -r "$state" ] && awk -v n="$1" '$2 == n { print $1; exit }' "$state"; }
record() { # name hash
    mkdir -p "$(dirname "$state")" || return 1
    { [ -r "$state" ] && awk -v n="$1" '$2 != n' "$state"; printf '%s %s\n' "$2" "$1"; } > "$state.new" && mv -f "$state.new" "$state"
}
unrecord() { [ -r "$state" ] || return 0; awk -v n="$1" '$2 != n' "$state" > "$state.new" && mv -f "$state.new" "$state"; }
reload() { systemctl --user daemon-reload || echo "daemon-reload failed: run it yourself: systemctl --user daemon-reload" >&2; }
need_src() { ls "$src"/* > /dev/null 2>&1 || { echo "No unit files in $src (this install has no bundle)." >&2; exit 1; }; }

cmd=${1:-}
[ "$#" -gt 0 ] && shift
dry=0
for a in "$@"; do
    case "$a" in
        --dry-run) dry=1 ;;
        *) echo "Unknown option: $a" >&2; echo "$usage" >&2; exit 2 ;;
    esac
done
case "$cmd" in
    help | --help | -h) help; exit 0 ;;
    install)
        need_src
        changed=0 skipped=0
        for f in "$src"/*; do
            n=${f##*/} t=$dest/$n
            if [ ! -e "$t" ]; then
                echo "install   $n"
                if [ "$dry" = 0 ]; then mkdir -p "$dest" && cp -- "$f" "$t" && record "$n" "$(sha "$t")" || { echo "Failed to write $t" >&2; exit 1; }; fi
                changed=1
            elif [ "$(sha "$t")" = "$(sha "$f")" ]; then
                echo "unchanged $n"
            elif [ "$(recorded "$n")" = "$(sha "$t")" ]; then
                echo "update    $n (installed earlier by this recipe, not modified since)"
                if [ "$dry" = 0 ]; then cp -- "$f" "$t" && record "$n" "$(sha "$t")"; fi
                changed=1
            else
                echo "SKIPPED   $n: $t exists and is not an unmodified file of this recipe; left alone (compare it with $f)" >&2
                skipped=1
            fi
        done
        if [ "$dry" = 1 ]; then echo "Dry run: nothing was written."; exit 0; fi
        [ "$changed" = 0 ] || reload
        echo
        echo "Nothing was started, enabled or pulled. Start when you are ready:"
        echo "  systemctl --user start datastore-pod.service"
        echo "  systemctl --user start kafka-pod.service"
        echo "Undo: ujust datastore remove (volumes and secrets are kept)."
        exit "$skipped"
        ;;
    status)
        need_src
        for f in "$src"/*; do
            n=${f##*/} t=$dest/$n
            if [ ! -e "$t" ]; then s=missing
            elif [ "$(recorded "$n")" = "$(sha "$t")" ]; then if [ "$(sha "$t")" = "$(sha "$f")" ]; then s="installed, current"; else s="installed, older than the image's file (run install)"; fi
            elif [ "$(sha "$t")" = "$(sha "$f")" ]; then s="present, identical, not tracked by this recipe"
            else s="present, differs (modified or not yours)"; fi
            printf '%-26s %s\n' "$n" "$s"
        done
        for u in datastore-pod.service kafka-pod.service; do printf '%-26s %s\n' "$u" "$(systemctl --user is-active "$u" 2> /dev/null)"; done
        exit 0
        ;;
    remove)
        [ -r "$state" ] || { echo "Nothing recorded: this recipe installed no files."; exit 0; }
        changed=0
        while read -r h n; do
            [ -n "$n" ] || continue
            t=$dest/$n
            if [ ! -e "$t" ]; then echo "gone      $n"; [ "$dry" = 1 ] || unrecord "$n"
            elif [ "$(sha "$t")" = "$h" ]; then echo "remove    $n"; if [ "$dry" = 0 ]; then rm -f -- "$t"; unrecord "$n"; fi; changed=1
            else echo "KEPT      $n: modified since the install; delete it yourself if you want it gone" >&2; fi
        done < <(cat "$state")
        if [ "$dry" = 1 ]; then echo "Dry run: nothing was removed."; exit 0; fi
        [ "$changed" = 0 ] || reload
        echo "Running units are not stopped (stop them first: systemctl --user stop datastore-pod.service kafka-pod.service). Data volumes and secrets are untouched."
        exit 0
        ;;
    "") echo "$usage" >&2; exit 2 ;;
    *) echo "Unknown command: $cmd" >&2; echo "$usage" >&2; exit 2 ;;
esac
