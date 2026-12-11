#!/bin/bash
# Ported from octarine-os (60-custom.just, recipe gnome-candy) for Dakota; see /usr/share/ublue-os/just/60-custom.just.
set -euo pipefail

# The shared menu helpers; when they are missing, define stubs that report "no menu available".
menu_lib="${OCTARINE_MENU_LIB:-/usr/share/dakota-layers/lib/menu.sh}"
# shellcheck source=/dev/null
if [ -r "$menu_lib" ]; then . "$menu_lib"; fi
if ! declare -F menu_ready >/dev/null; then
    menu_ready() { return 1; }
    menu_ready_one() { return 1; }
    menu_tty() { return 1; }
    menu_title() { printf '%s\n' "$1"; }
    menu_confirm() { return 1; }
fi

# Where the candy-for-gnome repository comes from, which revision to use, and its local checkout.
url="${CANDY_FOR_GNOME_URL:-https://github.com/redcodeworks/candy-for-gnome}"
ref="${CANDY_FOR_GNOME_REF:-main}"
dir="${XDG_CACHE_HOME:-$HOME/.cache}/candy-for-gnome/repo"

# Update the checkout when there is one, otherwise clone it.
if [ -d "$dir/.git" ]; then
    git -C "$dir" remote set-url origin "$url"
    git -C "$dir" fetch --quiet --tags origin
else
    mkdir -p "$(dirname "$dir")"
    git clone --quiet "$url" "$dir"
fi

# Check out the requested ref: the remote branch origin/<ref> when it exists, else <ref> itself
# (a tag or a commit), as a detached HEAD.
git -C "$dir" checkout --quiet --detach "$(git -C "$dir" rev-parse --verify --quiet "origin/$ref" || echo "$ref")"

# The recipes of candy-for-gnome run as you, from a branch that can move: the first time a new revision is about to run it is shown
# (commit, date, author, subject) and you are asked (default no); the approved commit is remembered, so the question comes back only
# when the repository has moved. CANDY_FOR_GNOME_REF=<full commit sha> pins it (no question); CANDY_FOR_GNOME_TRUST=1 skips the question
# (automation). Without a terminal and without either, it stops and says how.
rev=$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)
approved_file="${XDG_STATE_HOME:-$HOME/.local/state}/octarine-os/gnome-candy-approved"

# Ask unless: trust is switched on, the ref is a full commit sha (a pin), or this revision was
# approved before.
if [ "${CANDY_FOR_GNOME_TRUST:-}" != 1 ] && ! [[ "$ref" =~ ^[0-9a-f]{40}$ ]] && { [ -z "$rev" ] || [ "$rev" != "$(cat "$approved_file" 2>/dev/null)" ]; }; then
    echo "candy-for-gnome is about to run as you, from $url ($ref):"
    git -C "$dir" log -1 --date=short --format='  %h  %ad  %an: %s' 2>/dev/null || echo "  (revision unknown)"
    if menu_confirm "Run this version?" n; then
        if [ -n "$rev" ]; then mkdir -p "$(dirname "$approved_file")" && printf '%s\n' "$rev" >"$approved_file"; fi
    else
        echo "Not run. Look at it first: $dir (git log), then run again and answer y; to skip the question: CANDY_FOR_GNOME_TRUST=1 ujust gnome-candy ..., or pin a commit: CANDY_FOR_GNOME_REF=<full sha>."
        exit 0
    fi
fi
# No arguments in a terminal: a menu of the checked-out repository's public recipes (name - comment), read from the
# structured `just --dump --dump-format json` (never from the human `just --list`, which prints group headings).
# Private recipes and `default` are not offered; only REQUIRED parameters (no default) are asked for. A parser
# failure or no parser (jq, then python3) shows the plain recipe list instead, never a broken menu.
if [ "$#" -eq 0 ] && menu_ready_one; then
    # recipes_tsv: one line per offered recipe, "name<US>doc<US>required parameters" (US is the
    # unit separator, 0x1f), sorted by group and name; returns 1 when no parser is available.
    recipes_tsv() {
        local json
        json=$(just --justfile "$dir/justfile" --working-directory "$dir" --dump --dump-format json 2>/dev/null) || return 1
        if command -v jq >/dev/null 2>&1; then
            printf '%s' "$json" | jq -r '.recipes | to_entries | map(select(.value.private == false and .key != "default"))
                | map({n: .key, d: (.value.doc // ""), g: ([.value.attributes[]? | select(type == "object") | .group // empty] | first // "~"),
                       r: ([.value.parameters[]? | select(.default == null and .kind != "star") | .name] | join(" "))})
                | sort_by(.g, .n) | .[] | [.n, .d, .r] | join("\u001f")' 2>/dev/null
        elif command -v python3 >/dev/null 2>&1; then
            printf '%s' "$json" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
rows = []
for n, r in d["recipes"].items():
    if r.get("private") or n == "default":
        continue
    g = "~"
    for a in r.get("attributes", []):
        if isinstance(a, dict) and a.get("group"):
            g = a["group"]
            break
    req = [p["name"] for p in r.get("parameters", []) if p.get("default") is None and p.get("kind") != "star"]
    rows.append((g, n, r.get("doc") or "", " ".join(req)))
for g, n, doc, req in sorted(rows):
    print("\x1f".join([n, doc, req]))' 2>/dev/null
        else
            return 1
        fi
    }
    # specs: menu items "name^label"; required_of: the required parameter names per recipe.
    specs=()
    declare -A required_of=()
    if rows=$(recipes_tsv); then
        while IFS=$'\x1f' read -r rname rdoc rreq; do
            [ -n "$rname" ] || continue
            rdoc=${rdoc//^/ }
            specs+=("$rname^$rname${rdoc:+ - $rdoc}")
            required_of[$rname]=$rreq
        done <<<"$rows"
    fi
    # No parser or no recipes: fall back to the plain list.
    if [ "${#specs[@]}" -eq 0 ]; then
        echo "Recipes of candy-for-gnome (run: ujust gnome-candy <recipe>):"
        just --justfile "$dir/justfile" --working-directory "$dir" --summary | tr ' ' '\n' | sed 's/^/  /'
        exit 0
    fi
    # Run the chosen recipe, asking for each required parameter first.
    if menu_one "gnome-candy: choose a recipe" "${specs[@]}"; then
        vals=()
        for pname in ${required_of[$MENU_ONE]:-}; do
            read -r -p "$pname: " pval || pval=""
            if [ -z "$pval" ]; then echo "$pname is required; nothing run."; exit 0; fi
            vals+=("$pval")
        done
        exec just --justfile "$dir/justfile" --working-directory "$dir" "$MENU_ONE" "${vals[@]}"
    fi
    echo "Nothing chosen."
    exit 0
fi

# help: describe the command and list the recipes.
if [ "${1:-}" = help ] || [ "${1:-}" = --help ]; then
    echo "ujust gnome-candy [recipe [arguments]]: runs a recipe of github.com/redcodeworks/candy-for-gnome from a fresh checkout. Recipes:"
    just --justfile "$dir/justfile" --working-directory "$dir" --list --unsorted
    exit 0
fi

# Run the recipe given on the command line.
exec just --justfile "$dir/justfile" --working-directory "$dir" "$@"
