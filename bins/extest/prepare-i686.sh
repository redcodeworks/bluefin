#!/usr/bin/env bash
# Diagnostics and wiring for the 32-bit (i686) link of extest on the freedesktop SDK. Never fails the build by itself: the build that follows decides.
# i686-unknown-linux-gnu-gcc (toolchain-i386 extension) resolves the absolute paths of the 32-bit libc linker script (/lib/libc.so.6, /lib/ld-linux.so.2,
# /usr/lib/libc_nonshared.a) against its sysroot; the 32-bit libraries come from Compat.i386 (linked at /usr/lib/i386-linux-gnu). This prints what the
# toolchain says and links the 32-bit files into the sysroot's /lib and /usr/lib where they are missing.
set -uo pipefail
gcc32=i686-unknown-linux-gnu-gcc
compat=/usr/lib/i386-linux-gnu
echo "::group::i686 toolchain probe"
sysroot=$(${gcc32} -print-sysroot 2>&1); echo "sysroot: '${sysroot}'"
${gcc32} -print-search-dirs 2>&1 | head -20
echo "libc.so: $(${gcc32} -print-file-name=libc.so 2>&1)"
echo "toolchain-i386 files:"; ls /usr/lib/sdk/toolchain-i386 | head -20
echo "Compat.i386 libc files:"; ls -l "${compat}"/ld-linux* "${compat}"/libc.so* "${compat}"/libc_nonshared.a 2>&1 | head
echo "ld-linux.so.2 anywhere:"; find / -xdev -name 'ld-linux.so.2' 2>/dev/null | head
echo "clang bpf: $(clang --print-targets 2>&1 | grep -i bpf || echo 'NO bpf target')"
echo "::endgroup::"
root=${sysroot:-/}
[[ -d "${root}" ]] || { echo "sysroot ${root} does not exist"; exit 0; }
for d in "${root}/lib" "${root}/usr/lib"; do
    mkdir -p "${d}"
    for f in ld-linux.so.2 libc.so.6 libc.so libc_nonshared.a libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1 libgcc_s.so.1 libutil.so.1; do
        if [[ -e "${compat}/${f}" && ! -e "${d}/${f}" ]]; then ln -s "${compat}/${f}" "${d}/${f}" && echo "linked ${d}/${f}"; fi
    done
done
exit 0
