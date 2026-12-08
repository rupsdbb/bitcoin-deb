#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Smoke test of the staged bitcoin-knots package, before it is built:
#   smoke-test.sh <staging-root> <expected-version, e.g. 29.5.1>
# Every program's libraries resolve and it reports the expected version; bitcoind starts with
# the package's default bitcoin.conf (datadir moved into a scratch directory, regtest), answers
# bitcoin-cli through the group-readable cookie, creates a wallet, mines 101 blocks, and
# stops cleanly. Runs in a network namespace with only loopback.
set -euo pipefail
ST=$1; WANT=$2
fail() { echo "SMOKE FAIL: $*" >&2; exit 1; }

for p in bitcoind bitcoin-cli bitcoin-wallet; do
  b=$ST/usr/bin/$p
  [ -x "$b" ] || fail "no executable usr/bin/$p"
  if ldd "$b" | grep -q 'not found'; then ldd "$b" >&2; fail "$p: unresolved libraries"; fi
  "$b" -version 2>/dev/null | sed -n 1p | grep -qF "v$WANT.knots" || fail "$p -version does not report v$WANT.knots…"
done
echo "versions: $("$ST/usr/bin/bitcoind" -version | sed -n 1p)"

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -m 0750 "$T/data"
sed "s#^datadir=.*#datadir=$T/data#" "$ST/usr/share/bitcoin-knots/bitcoin.conf" > "$T/bitcoin.conf"
# (rpcbind is per network: the package's [main] entry does not apply to regtest; without one,
# bitcoind would also bind ::1, which fails on machines with IPv6 disabled)
printf '\n[regtest]\nrpcbind=127.0.0.1\nrpcallowip=127.0.0.1\n' >> "$T/bitcoin.conf"
cat > "$T/run.sh" <<'EOS'
set -eu
ip link set lo up 2>/dev/null || true
B=$1/usr/bin T=$2
"$B/bitcoind" -conf="$T/bitcoin.conf" -regtest -daemonwait -listen=0 -printtoconsole=0 >/dev/null
cli() { "$B/bitcoin-cli" -conf="$T/bitcoin.conf" -regtest -rpcwait -rpcwaittimeout=60 "$@"; }
trap 'cli stop >/dev/null 2>&1 || true' EXIT
cli getblockchaininfo >/dev/null
stat -c '%a' "$T/data/regtest/.cookie"
cli -named createwallet wallet_name=smoke descriptors=true >/dev/null
addr=$(cli getnewaddress)
cli generatetoaddress 101 "$addr" >/dev/null
echo "blocks $(cli getblockcount) balance $(cli getbalance)"
cli stop >/dev/null; trap - EXIT
for i in $(seq 60); do [ -e "$T/data/regtest/bitcoind.pid" ] || exit 0; sleep 1; done
echo "bitcoind did not stop" >&2; exit 1
EOS
rc=0
out=$(cd "$T" && HOME=$T timeout 180 unshare -rn bash "$T/run.sh" "$ST" "$T" 2>&1) || rc=$?
show() { echo "output:" >&2; sed 's/^/  | /' <<<"$out" >&2; tail -n 15 "$T/data/regtest/debug.log" 2>/dev/null | sed 's/^/  log| /' >&2; }
[ "$rc" = 0 ] || { show; fail "regtest run failed (exit $rc)"; }
grep -qx '640' <<<"$out" || { show; fail "the RPC cookie is not group-readable (rpccookieperms=group)"; }
grep -qx 'blocks 101 balance 50.00000000' <<<"$out" || { show; fail "unexpected chain state"; }
echo "smoke test OK: default bitcoin.conf, regtest node, group-readable cookie, wallet, 101 blocks mined, clean stop"
