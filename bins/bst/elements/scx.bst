kind: manual

# The sched_ext schedulers of bins/scx/schedulers.tsv (sched-ext/scx, GPL-2.0), Rust with BPF programs: scx_rusty scx_lavd scx_cake scx_bpfland scx_cosmos scx_flash scx_p2dq. One cargo
# invocation for all of them (-p per scheduler; tests/check.py asserts this list equals schedulers.tsv). The BPF side needs clang with the bpf target (freedesktop-sdk's llvm enables
# X86;AMDGPU;NVPTX;BPF), checked below the way bins/scx/check-bpf-clang.sh did on Ubuntu (the flags scx passes: -mllvm -disable-ldsx, and -disable-gotox from clang 22). The crates come
# from the `cargo` source (vendored into ./crates, .cargo/config written by the source, offline build). Fill `ref:` with bins/bst/track.sh scx.
# Element names that are GUESSES until the first replay: components/cmake.bst, components/protobuf.bst (protoc), components/libseccomp.bst, components/libbpf.bst, components/elfutils.bst,
# components/llvm.bst, components/zlib.bst; scx's INSTALL.md also lists pahole (not needed to compile; left out).

build-depends:
- dakota.bst:freedesktop-sdk.bst:components/rust.bst
- dakota.bst:freedesktop-sdk.bst:public-stacks/buildsystem-make.bst
- dakota.bst:freedesktop-sdk.bst:components/cmake.bst
- dakota.bst:freedesktop-sdk.bst:components/pkg-config.bst
- dakota.bst:freedesktop-sdk.bst:components/protobuf.bst
- dakota.bst:freedesktop-sdk.bst:components/llvm.bst

depends:
- dakota.bst:freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- dakota.bst:freedesktop-sdk.bst:components/libbpf.bst
- dakota.bst:freedesktop-sdk.bst:components/elfutils.bst
- dakota.bst:freedesktop-sdk.bst:components/libseccomp.bst
- dakota.bst:freedesktop-sdk.bst:components/zlib.bst

variables:
  schedulers: scx_rusty scx_lavd scx_cake scx_bpfland scx_cosmos scx_flash scx_p2dq

config:
  build-commands:
  - |
    # hard assertion for the BPF clang: bpf target present and the options scx passes accepted
    clang --version | head -2
    clang --print-targets | grep -qiE '^[[:space:]]+bpf\b' || { echo "clang has no bpf target"; clang --print-targets; exit 1; }
    ver=$(clang --version | sed -n 's/.*version \([0-9]*\)\..*/\1/p' | head -1)
    t=$(mktemp -d)
    : > "${t}/e.c"
    opts="-mllvm -disable-ldsx"
    [ "${ver}" -lt 22 ] || opts="${opts} -mllvm -disable-gotox"
    clang -target bpf -mcpu=v4 ${opts} -c "${t}/e.c" -o "${t}/e.o" || { echo "clang ${ver} rejects ${opts} for -target bpf -mcpu=v4"; exit 1; }
    echo "ok: clang ${ver} has bpf and accepts ${opts}"
    rm -rf "${t}"
  - |
    export CARGO_HOME="$PWD/.cargo-home" BPF_CLANG=clang
    pkgs=""
    for n in %{schedulers}; do pkgs="${pkgs} -p ${n}"; done
    cargo build --release --frozen --offline ${pkgs}

  install-commands:
  - |
    rec="%{install-root}/usr/share/dakota-bins/scx-record"
    install -D -m 0644 LICENSE "${rec}/scx-LICENSE"
    for n in %{schedulers}; do
      install -D -m 0755 "target/release/${n}" "%{install-root}/usr/bin/${n}"
      sdir=$(find scheds -mindepth 2 -maxdepth 2 -type d -name "${n}" | head -n1)
      test -n "${sdir}"
      # most scheduler directories carry their own LICENSE; scx_cake's does not and the repository LICENSE covers it
      if [ -s "${sdir}/LICENSE" ]; then install -D -m 0644 "${sdir}/LICENSE" "${rec}/${n}-LICENSE"; fi
    done

sources:
- kind: git
  url: github:sched-ext/scx.git
  # tag v1.1.4 (annotated) = this commit; bins/scx/upstream.env holds the same pin and tests/check.py compares them
  ref: e7b3a219617472cf78880ac424714e52c932db61
# must stay AFTER the source that stages Cargo.lock
- kind: cargo
  ref: []
