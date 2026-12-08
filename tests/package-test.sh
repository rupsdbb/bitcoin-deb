#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Install, service, sandbox, cookie access, upgrade, remove and purge of a built package.
#
#   tests/package-test.sh <bitcoin-knots_*.deb>
#
# TEST MACHINE ONLY: installs and purges bitcoin-knots, and deletes /var/lib/bitcoind, the
# bitcoin user and /etc/bitcoin at the start and the end. It writes a regtest bitcoin.conf
# before installing (the package keeps an existing one), so no mainnet sync starts.
set -u
DEB=$(readlink -f "$1")
[ -f "$DEB" ] || { echo "usage: $0 <bitcoin-knots_*.deb>" >&2; exit 2; }
P=0 F=0
t() { local what=$1; shift; if "$@" >/dev/null 2>&1; then echo "PASS: $what"; P=$((P + 1)); else echo "FAIL: $what"; F=$((F + 1)); fi; }
CONF=/etc/bitcoin/bitcoin.conf
cli() { sudo bitcoin-cli -conf=$CONF -rpcwait -rpcwaittimeout=60 "$@"; }
active() { systemctl is-active --quiet bitcoind; }
wait_active() { for _ in $(seq 60); do active && return 0; sleep 1; done; return 1; }
pid() { systemctl show -P MainPID bitcoind; }
wipe() {
  sudo apt-get purge -y -qq bitcoin-knots >/dev/null 2>&1 || true
  sudo rm -rf /var/lib/bitcoind /etc/bitcoin /etc/systemd/system/bitcoind.service.d
  sudo deluser --quiet --remove-home bkntest >/dev/null 2>&1 || true
  sudo deluser --system --quiet bitcoin >/dev/null 2>&1 || true
  sudo systemctl daemon-reload
}
wipe

echo "--- installation"
sudo install -d -m 0755 /etc/bitcoin
printf 'datadir=/var/lib/bitcoind\nserver=1\nrpccookieperms=group\nregtest=1\n[regtest]\nlisten=0\nrpcbind=127.0.0.1\nrpcallowip=127.0.0.1\n' | sudo tee $CONF >/dev/null
t "apt install of the package" sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$DEB"
t "bitcoin system user and group" bash -c "getent passwd bitcoin | grep -q ':/var/lib/bitcoind:' && getent group bitcoin"
t "existing bitcoin.conf kept (regtest)" sudo grep -qx 'regtest=1' $CONF
t "/etc/bitcoin is root:bitcoin 0750" bash -c "[ \"\$(stat -c '%U:%G %a' /etc/bitcoin)\" = 'root:bitcoin 750' ]"
t "/var/lib/bitcoind is bitcoin:bitcoin 0750" bash -c "[ \"\$(sudo stat -c '%U:%G %a' /var/lib/bitcoind)\" = 'bitcoin:bitcoin 750' ]"
t "service enabled" systemctl is-enabled --quiet bitcoind
t "service active (Type=notify: ready)" wait_active
t "bitcoin-cli -conf reaches the node (regtest)" bash -c "sudo bitcoin-cli -conf=$CONF -rpcwait -rpcwaittimeout=60 getblockchaininfo | grep -q '\"chain\": \"regtest\"'"
t "runs as bitcoin" bash -c "[ \"\$(ps -o user= -p $(pid))\" = bitcoin ]"
t "cookie is bitcoin-group readable" bash -c "[ \"\$(sudo stat -c '%G %a' /var/lib/bitcoind/regtest/.cookie)\" = 'bitcoin 640' ]"
sudo adduser --quiet --disabled-password --gecos '' bkntest >/dev/null 2>&1; sudo adduser --quiet bkntest bitcoin >/dev/null
t "regtest/ is created 0700 by bitcoind (README.Debian: chmod 0750 for group access)" bash -c "[ \"\$(sudo stat -c '%a' /var/lib/bitcoind/regtest)\" = 700 ]"
sudo chmod 0750 /var/lib/bitcoind/regtest
t "a member of the bitcoin group uses bitcoin-cli -conf" sudo -u bkntest bitcoin-cli -conf=$CONF getblockcount
t "others cannot read bitcoin.conf" bash -c "! sudo -u nobody cat $CONF"
t "wallet and mining work" bash -c "a=\$(sudo bitcoin-cli -conf=$CONF -named createwallet wallet_name=t >/dev/null && sudo bitcoin-cli -conf=$CONF getnewaddress) && sudo bitcoin-cli -conf=$CONF generatetoaddress 101 \$a >/dev/null && [ \"\$(sudo bitcoin-cli -conf=$CONF getblockcount)\" = 101 ]"
t "sandbox: ProtectSystem=strict, no capabilities" bash -c "[ \"\$(systemctl show -P ProtectSystem bitcoind)\" = strict ] && [ -z \"\$(systemctl show -P CapabilityBoundingSet bitcoind)\" ]"
t "pid file in /run/bitcoind" sudo test -s /run/bitcoind/bitcoind.pid
t "programs, man pages, completion, example conf" bash -c "for p in bitcoind bitcoin-cli bitcoin-wallet; do command -v \$p && [ -f /usr/share/man/man1/\$p.1.gz ] || exit 1; done; [ -f /usr/share/bash-completion/completions/bitcoin-cli ] && [ -f /usr/share/doc/bitcoin-knots/examples/bitcoin.conf.gz ]"
t "developer tools not installed (bitcoin-tx, bitcoin-util)" bash -c "! command -v bitcoin-tx && ! command -v bitcoin-util"
t "dpkg --verify clean" bash -c "[ -z \"\$(dpkg --verify bitcoin-knots)\" ]"

echo "--- reinstall/upgrade"
p1=$(pid)
t "reinstall" sudo dpkg -i "$DEB"
t "  restarts the enabled service" bash -c "wait_() { for _ in \$(seq 60); do systemctl is-active --quiet bitcoind && break; sleep 1; done; }; wait_; [ \"\$(systemctl show -P MainPID bitcoind)\" != $p1 ]"
t "  chain kept across the restart" bash -c "[ \"\$(sudo bitcoin-cli -conf=$CONF -rpcwait -rpcwaittimeout=60 getblockcount)\" = 101 ]"
sudo systemctl disable --now bitcoind >/dev/null 2>&1
t "reinstall while disabled" sudo dpkg -i "$DEB"
t "  leaves it stopped and disabled" bash -c "! systemctl is-active --quiet bitcoind && ! systemctl is-enabled --quiet bitcoind"
sudo systemctl enable --now bitcoind >/dev/null 2>&1; wait_active

echo "--- remove and purge"
t "apt remove" sudo apt-get remove -y -qq bitcoin-knots
t "  stops the node" bash -c "! systemctl is-active --quiet bitcoind"
t "  keeps bitcoin.conf and the data" bash -c "sudo test -f $CONF && sudo test -d /var/lib/bitcoind/regtest/blocks"
t "reinstall after remove" sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$DEB"
t "  starts the (still enabled) node again" wait_active
t "  with the old chain" bash -c "[ \"\$(sudo bitcoin-cli -conf=$CONF -rpcwait -rpcwaittimeout=60 getblockcount)\" = 101 ]"
t "apt purge" sudo apt-get purge -y -qq bitcoin-knots
t "  removes bitcoin.conf" bash -c "! sudo test -e $CONF"
t "  keeps the data directory and the user" bash -c "sudo test -d /var/lib/bitcoind/regtest && getent passwd bitcoin"

echo "--- fresh installation with the package's own bitcoin.conf"
sudo systemctl mask bitcoind >/dev/null 2>&1   # no mainnet sync on the test machine
t "install with no bitcoin.conf" sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$DEB"
t "  writes the default bitcoin.conf (root:bitcoin 0640)" bash -c "sudo cmp -s $CONF /usr/share/bitcoin-knots/bitcoin.conf && [ \"\$(sudo stat -c '%U:%G %a' $CONF)\" = 'root:bitcoin 640' ]"
sudo systemctl unmask bitcoind >/dev/null 2>&1

wipe
printf '\n%s passed, %s failed\n' "$P" "$F"; [ "$F" = 0 ]
