kind: manual

# stb (public domain / MIT), headers only, a build dependency of noctalia: stb/stb_image_resize2.h and stb/stb_image_write.h. stb_image_resize2.h was REMOVED from nothings/stb on
# 2026-10-19 (commit db69a229 "deprecate stb_image_resize and stb_sprintf as they're moved to their own repos"), so the pin is its parent, 904aa67e (2026-03-13, stb_image_resize 2.18),
# where both headers exist. buildsystem-make brings sh and install into the sandbox.

build-depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-make.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

config:
  install-commands:
  - |
    install -D -m 0644 stb_image_resize2.h "%{install-root}/usr/include/stb/stb_image_resize2.h"
    install -D -m 0644 stb_image_write.h "%{install-root}/usr/include/stb/stb_image_write.h"
    install -D -m 0644 LICENSE "%{install-root}/usr/share/dakota-bins/noctalia-deps/stb-LICENSE"

sources:
- kind: git
  url: github:nothings/stb.git
  ref: 904aa67e1e2d1dec92959df63e700b166d5c1022
