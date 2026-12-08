#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Offline test of watch-bitcoin-releases.sh: a copy of the kit whose build script is a
# stand-in, and a local directory tree (file:// URL) in place of Knots' file server.
# No network, no sudo.
set -u
KIT=$(cd "$(dirname "$0")/.." && pwd)
P=0 F=0
ok() { if [ "$1" = "$2" ]; then echo "PASS: $3"; P=$((P + 1)); else echo "FAIL: $3 (got '$1', want '$2')"; F=$((F + 1)); fi; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/kit/lib" "$T/files"; cp "$KIT/watch-bitcoin-releases.sh" "$T/kit/"; cp "$KIT/lib/releases.sh" "$T/kit/lib/"
cat > "$T/kit/config.env" <<EOT
FILES_URL=file://$T/files
WORKSPACE=$T/ws
WATCH_NOTIFY="cat >> $T/notified"
EOT
# Stand-in build: the result comes from $T/result; records its arguments; writes state as the
# real build does on success.
cat > "$T/kit/build-bitcoin-deb.sh" <<'EOT'
#!/bin/bash
echo "$@" >> "$T_DIR/calls"
r=$(cat "$T_DIR/result")
case $r in
  ok) a=$(dpkg --print-architecture); mkdir -p "$T_DIR/ws/state/$a"
      printf 'LAST_RELEASE=%s\nLAST_UPSTREAM=%s+knots%s\n' "$1" "${1%%.knots*}" "${1##*.knots}" > "$T_DIR/ws/state/$a/last.env"
      echo "  /out/bitcoin-knots_x_$a.deb"; exit 0 ;;
  review) echo "STOPPED FOR REVIEW: release $1 is not yet reviewed"; exit 3 ;;
  *) echo "boom"; exit 1 ;;
esac
EOT
chmod +x "$T/kit/build-bitcoin-deb.sh"; export T_DIR=$T
rel() { mkdir -p "$T/files/${1%%.*}.x/$1"; }
W() { "$T/kit/watch-bitcoin-releases.sh" "$@" >"$T/out" 2>&1; echo $?; }
calls() { wc -l < "$T/calls" 2>/dev/null | tr -d ' ' || echo 0; }

ok "$(W)" 1 "no release: lookup fails"
rel 28.1.knots20250305; rel 29.4.knots20260508; rel 29.4.1.knots20260508; rel 29.5.knots20260508.rc1; mkdir -p "$T/files/29.x/test"
# Names that are not releases, listed last (the server's order is not ours to choose).
mkdir -p "$T/files/30.x/zz-not-a-release"
ok "$(W --check)" 4 "--check reports a new release"
grep -q 'new Bitcoin Knots release: 29.4.1.knots20260508 ' "$T/out"; ok $? 0 "newest by version (29.4.1 > 29.4; rc and other names ignored)"
echo review > "$T/result"
ok "$(W)" 3 "new release stops for review"
grep -q 'accept-upstream' "$T/notified"; ok $? 0 "review report sent to the notify command"
ok "$(sed -n 1p "$T/calls")" "29.4.1.knots20260508 --prune 2" "build called with the release and --prune 2"
ok "$(W)" 0 "not retried automatically"; ok "$(calls)" 1 "  (no second build)"
echo ok > "$T/result"
ok "$(W --retry)" 0 "--retry builds it"
ok "$(W)" 0 "built release: nothing to do"; ok "$(calls)" 2 "  (no further build)"
rel 29.4.2.knots20260508; echo fail > "$T/result"
ok "$(W -- --no-lintian)" 1 "failed build reported"
ok "$(sed -n 3p "$T/calls")" "29.4.2.knots20260508 --no-lintian" "build options after -- replace the default"
ok "$(W -- --accept-upstream)" 2 "--accept-upstream refused for unattended builds"
rel 30.0.knots20270101
ok "$(W --check)" 4 "a new major series (30.x) is found"
grep -q 'release: 30.0.knots20270101 ' "$T/out"; ok $? 0 "  and it is the newest"
ok "$(W --min-age 1)" 0 "--min-age waits for a newly seen release"; ok "$(calls)" 3 "  (no build yet)"
printf '\n%s passed, %s failed\n' "$P" "$F"; [ "$F" = 0 ]
