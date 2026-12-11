kind: stack

# Every component of bins/components.tsv in ONE element, so a single `bst build all.bst` builds them in one session (the junction, the pulls of the prebuilt freedesktop-sdk artifacts and
# the caches are shared). tests/check.py asserts this list equals bins/components.tsv. Each component is then checked out on its own (`artifact checkout --deps none <c>.bst`).
depends:
- scx.bst
- extest.bst
- gamemode.bst
- fuse2.bst
- pcp.bst
- niri.bst
- noctalia.bst
