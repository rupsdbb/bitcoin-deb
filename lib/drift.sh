#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Upstream files the packaging depends on, compared with the copies last reviewed.
#
#   drift.sh snapshot <src-dir> <bin-dir> <reviewed-dir>   record them as reviewed
#   drift.sh compare  <reviewed-dir> <src-dir> <bin-dir>   exit 1 (diff on stdout) if changed
#
# src-dir: the unpacked source tarball; bin-dir: the unpacked binary tarball.
#   COPYING                        the licence (copied into the package's copyright file)
#   bitcoind.service.upstream      contrib/init/bitcoind.service, which packaging/bitcoind.service follows
#   release-files                  the file list of the binary tarball (what the package picks from)
set -euo pipefail
gather() {  # src bin out
  mkdir -p "$3"
  cp "$1/COPYING" "$3/COPYING"
  cp "$1/contrib/init/bitcoind.service" "$3/bitcoind.service.upstream"
  (cd "$2" && find . -mindepth 1 \( -type f -o -type l \) ! -name .done -printf '%P\n' | LC_ALL=C sort) > "$3/release-files"
}
case $1 in
  snapshot) gather "$2" "$3" "$4" ;;
  compare)
    T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
    gather "$3" "$4" "$T"
    rc=0
    for f in COPYING bitcoind.service.upstream release-files; do
      diff -u --label "reviewed/$f" --label "release/$f" "$2/$f" "$T/$f" || rc=1
    done
    exit $rc ;;
  *) echo "usage: drift.sh snapshot|compare ..." >&2; exit 2 ;;
esac
