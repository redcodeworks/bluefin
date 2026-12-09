#!/usr/bin/env bash
# Build libextest.so (x86_64 only) from the pinned source (already checked out by lib/fetch-source.sh) and stage the image content:
#
#   build.sh <upstream.env> <source dir> <out dir>
#
# The library becomes lib64/libextest.so and, as the same file, lib/x86_64-linux-gnu/libextest.so (Dakota's dynamic loader $LIB is lib/x86_64-linux-gnu, so
# LD_PRELOAD=<dir>/$LIB/libextest.so finds it). There is no 32-bit build: Steam's client is 64-bit (Kevin, 2026-12-09). Upstream's .cargo/config.toml defaults to
# i686, so the target is named explicitly. cargo runs with --locked.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
envfile="${1:?upstream.env}"
srcdir="${2:?source dir}"
out="${3:?out dir}"
stage="${STAGE_SH:-${here}/../lib/stage.sh}"

(cd "${srcdir}" && cargo build --release --locked --target x86_64-unknown-linux-gnu)
"${stage}" --out "${out}" --env "${envfile}" --src "${srcdir}" \
    --bin target/x86_64-unknown-linux-gnu/release/libextest.so:lib64/libextest.so \
    --bin target/x86_64-unknown-linux-gnu/release/libextest.so:lib/x86_64-linux-gnu/libextest.so \
    --license LICENSE:extest-LICENSE \
    --elf-x86-64 lib64/libextest.so --elf-x86-64 lib/x86_64-linux-gnu/libextest.so \
    --info 'targets: x86_64-unknown-linux-gnu (lib64/libextest.so and lib/x86_64-linux-gnu/libextest.so, the same file; 32-bit dropped 2026-12-09)'
