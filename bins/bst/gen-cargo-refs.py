#!/usr/bin/env python3
"""Generate the crate list of a BuildStream `cargo2` source from a Cargo.lock.

    gen-cargo-refs.py <Cargo.lock>                      print the `ref:` entries
    gen-cargo-refs.py <Cargo.lock> <element.bst>        rewrite the block between the markers in the element

The element holds, inside its cargo2 source,

      ref:
      # BEGIN generated crates (bins/bst/gen-cargo-refs.py from <Cargo.lock of the pinned source>)
      ...
      # END generated crates

and only the lines between the markers are replaced. Same data as Dakota's files/scripts/generate_cargo_sources.py (name, version, checksum of every crates.io registry package of the
lock), in lock order. Workspace members have no `source` and are skipped. A git dependency, another registry or a registry package without a checksum is an ERROR: cargo2 would then need
other source kinds, and a silent omission would fail the offline build much later. Run it with python3 -I (tomllib, Python 3.11+).
"""
import re
import sys
import tomllib

REGISTRY = "registry+https://github.com/rust-lang/crates.io-index"


def refs(lock_path, indent="  "):
    with open(lock_path, "rb") as f:
        data = tomllib.load(f)
    out = []
    for pkg in data.get("package", []):
        source = pkg.get("source")
        if source is None:
            continue
        if source != REGISTRY:
            sys.exit(f"gen-cargo-refs.py: {pkg['name']} {pkg['version']} has source {source!r}: only crates.io is supported (cargo2 needs another source kind for it)")
        if not pkg.get("checksum"):
            sys.exit(f"gen-cargo-refs.py: {pkg['name']} {pkg['version']} has no checksum")
        out += [f"{indent}- kind: registry", f"{indent}  name: {pkg['name']}", f"{indent}  version: {pkg['version']}", f"{indent}  sha: {pkg['checksum']}"]
    if not out:
        sys.exit("gen-cargo-refs.py: no registry package in the lock")
    return out


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    if len(sys.argv) == 2:
        print("\n".join(refs(sys.argv[1])))
        return
    text = open(sys.argv[2]).read()
    m = re.search(r"^( *)# BEGIN generated crates.*\n.*?^\1# END generated crates\n", text, re.S | re.M)
    if not m:
        sys.exit(f"gen-cargo-refs.py: {sys.argv[2]} has no BEGIN/END generated crates markers")
    indent = m.group(1)
    begin = text[m.start():text.index("\n", m.start()) + 1]
    block = begin + "\n".join(refs(sys.argv[1], indent)) + "\n" + indent + "# END generated crates\n"
    open(sys.argv[2], "w").write(text[:m.start()] + block + text[m.end():])
    print(f"{sys.argv[2]}: {len(refs(sys.argv[1]))//4} crates")


if __name__ == "__main__":
    main()
