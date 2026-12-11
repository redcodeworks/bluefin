kind: junction

# projectbluefin/dakota at the commit the current stable image was built from: the release stable-20261210 says "built from hotfix/stable-20261209 at a1d710dc" (the tag
# itself points at 96f2055; the image's own source commit is the pin). Its elements/freedesktop-sdk.bst pins freedesktop-sdk-26.08.6 (c5c56baf) with Dakota's patch queue,
# the same pin as at stable-20261208 (commit 4e72c01c, the 20261207 image).
# Bump: see CLAUDE.md ("pcp component, BuildStream"). The options below are Dakota's defaults, written out so a change of Dakota's defaults cannot slip in unseen.
sources:
- kind: git
  url: github:projectbluefin/dakota.git
  ref: a1d710dc4462bb57483be21404d64c51c9961b43

config:
  # Dakota's elements name their git hosts with aliases of Dakota's own project (include/aliases.yml). Mirrors of THIS project only reach a subproject's sources through a mapping like this:
  # BuildStream's Project.get_alias_uris delegates the translation of a mapped alias to the parent project (bins/bst/project.conf), and with it the mirrors. Only `gnome` is mapped (the
  # gnome-build-meta junction source); `map-aliases: identity` would require every alias Dakota uses to exist in our project.
  aliases:
    gnome: gnome
  options:
    x86_64_v3: true
    gaming: false
    secure_boot_signing: false
