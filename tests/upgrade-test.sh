#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Upgrade of an installed node through a signed APT repository, as a client sees it:
#
#   tests/upgrade-test.sh <old.deb> <new.deb>
#
# Publishes <old.deb> with publish-bitcoin-deb.sh into a throw-away repository
# (/srv/apt/bitcoin-upgrade-test, its own apt keyring), installs it with apt on this machine
# (regtest bitcoin.conf, so nothing syncs), creates chain data, a wallet, an edit of
# bitcoin.conf and a systemd drop-in, then publishes <new.deb> into the same repository and
# upgrades with apt-get. Checks the version change, that data, wallet, settings and drop-in
# survive, that the service was restarted and runs the new program, and dpkg --verify.
#
# TEST MACHINE ONLY: like tests/package-test.sh it purges bitcoin-knots and deletes
# /var/lib/bitcoind, /etc/bitcoin and the bitcoin user. Needs config.env (MAINTAINER, and
# REPO_KEY or none: publish --init then makes a key and records it there).
set -u
KIT=$(cd "$(dirname "$0")/.." && pwd)
OLD=$(readlink -f "$1"); NEW=$(readlink -f "$2")
[ -f "$OLD" ] && [ -f "$NEW" ] || { echo "usage: $0 <old.deb> <new.deb>" >&2; exit 2; }
OLDV=$(dpkg-deb -f "$OLD" Version); NEWV=$(dpkg-deb -f "$NEW" Version)
dpkg --compare-versions "$NEWV" gt "$OLDV" || { echo "$NEWV is not newer than $OLDV" >&2; exit 2; }
P=0 F=0
t() { local what=$1; shift; if "$@" >/dev/null 2>&1; then echo "PASS: $what"; P=$((P + 1)); else echo "FAIL: $what"; F=$((F + 1)); fi; }
R=/srv/apt/bitcoin-upgrade-test
KR=/etc/apt/keyrings/bitcoin-upgrade-test.gpg
SRC=/etc/apt/sources.list.d/bitcoin-upgrade-test.sources
CONF=/etc/bitcoin/bitcoin.conf
DROPIN=/etc/systemd/system/bitcoind.service.d/upgrade-test.conf
cli() { sudo bitcoin-cli -conf=$CONF -rpcwait -rpcwaittimeout=60 "$@"; }
wait_active() { for _ in $(seq 60); do systemctl is-active --quiet bitcoind && return 0; sleep 1; done; return 1; }
installed() { dpkg-query -W -f='${Version}' bitcoin-knots 2>/dev/null; }
wipe() {
  sudo apt-get purge -y -qq bitcoin-knots >/dev/null 2>&1 || true
  sudo rm -rf /var/lib/bitcoind /etc/bitcoin /etc/systemd/system/bitcoind.service.d "$R" "$SRC" "$KR"
  sudo deluser --system --quiet bitcoin >/dev/null 2>&1 || true
  sudo systemctl daemon-reload
  sudo apt-get update -qq >/dev/null 2>&1 || true
}
wipe
echo "--- $OLDV from the repository"
t "publish $OLDV (--init: repository, key, client files)" "$KIT/publish-bitcoin-deb.sh" --init --repo "$R" --keyring "$KR" --url "file://$R" "$OLD"
t "client set up from the published bitcoin.sources" sudo cp "$R/bitcoin.sources" "$SRC"
t "apt update accepts the signed repository (no errors or warnings)" bash -c "! sudo apt-get update 2>&1 | grep -E '^(W|E|Err):' && apt-cache policy bitcoin-knots | grep -q 'Candidate: $OLDV'"
sudo install -d -m 0755 /etc/bitcoin
printf 'datadir=/var/lib/bitcoind\nserver=1\nrpccookieperms=group\nregtest=1\n[regtest]\nlisten=0\nrpcbind=127.0.0.1\nrpcallowip=127.0.0.1\n' | sudo tee $CONF >/dev/null
t "apt install bitcoin-knots gets $OLDV" bash -c "sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq bitcoin-knots && [ \"\$(dpkg-query -W -f='\${Version}' bitcoin-knots)\" = '$OLDV' ]"
t "node running" wait_active
t "wallet and 101 blocks" bash -c "a=\$(sudo bitcoin-cli -conf=$CONF -rpcwait -rpcwaittimeout=60 -named createwallet wallet_name=up load_on_startup=true >/dev/null && sudo bitcoin-cli -conf=$CONF getnewaddress) && sudo bitcoin-cli -conf=$CONF generatetoaddress 101 \$a >/dev/null"
echo '# edited by the administrator' | sudo tee -a $CONF >/dev/null
sudo install -d /etc/systemd/system/bitcoind.service.d
printf '[Service]\nEnvironment=UPGRADE_TEST=kept\n' | sudo tee $DROPIN >/dev/null
sudo systemctl daemon-reload; sudo systemctl restart bitcoind; wait_active
CONF_SUM=$(sudo sha256sum $CONF | cut -d' ' -f1)
PID1=$(systemctl show -P MainPID bitcoind)

echo "--- upgrade to $NEWV"
t "publish $NEWV into the same repository" "$KIT/publish-bitcoin-deb.sh" --repo "$R" --keyring "$KR" "$NEW"
t "apt sees $NEWV as the candidate" bash -c "sudo apt-get update -qq && apt-cache policy bitcoin-knots | grep -q 'Candidate: $NEWV'"
t "apt-get upgrade installs it" bash -c "sudo env DEBIAN_FRONTEND=noninteractive apt-get upgrade -y -qq && [ \"\$(dpkg-query -W -f='\${Version}' bitcoin-knots)\" = '$NEWV' ]"
t "  the old version stays available for a rollback" bash -c "apt-cache madison bitcoin-knots | grep -q ' $OLDV '"
t "  service restarted (new process)" bash -c "for _ in \$(seq 60); do systemctl is-active --quiet bitcoind && [ \"\$(systemctl show -P MainPID bitcoind)\" != '$PID1' ] && exit 0; sleep 1; done; exit 1"
want=$(dpkg-deb --fsys-tarfile "$NEW" | tar -xO ./usr/bin/bitcoind | sha256sum | cut -d' ' -f1)
t "  the running bitcoind is the new package's program" bash -c "[ \"\$(sudo sha256sum /proc/\$(systemctl show -P MainPID bitcoind)/exe | cut -d' ' -f1)\" = '$want' ]"
t "  bitcoin.conf unchanged (administrator's edit kept)" bash -c "[ \"\$(sudo sha256sum $CONF | cut -d' ' -f1)\" = '$CONF_SUM' ]"
t "  systemd drop-in kept and in effect" bash -c "systemctl show -P Environment bitcoind | grep -q UPGRADE_TEST=kept"
t "  chain kept (101 blocks)" bash -c "[ \"\$(sudo bitcoin-cli -conf=$CONF -rpcwait -rpcwaittimeout=60 getblockcount)\" = 101 ]"
t "  wallet kept and loaded" bash -c "sudo bitcoin-cli -conf=$CONF -rpcwait -rpcwaittimeout=60 listwallets | grep -q '\"up\"'"
t "  still enabled" systemctl is-enabled --quiet bitcoind
t "  dpkg --verify clean" bash -c "[ -z \"\$(dpkg --verify bitcoin-knots)\" ]"
t "  no files of the old package left behind" bash -c "[ -z \"\$(comm -23 <(dpkg-deb -c '$OLD' | awk '{print \$6}' | sed 's#^\./#/#; s#/\$##' | sort) <(dpkg-deb -c '$NEW' | awk '{print \$6}' | sed 's#^\./#/#; s#/\$##' | sort) | while read -r f; do [ -e \"\$f\" ] && echo \"\$f\"; done)\" ]"

wipe
printf '\n%s passed, %s failed\n' "$P" "$F"; [ "$F" = 0 ]
