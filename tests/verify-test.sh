#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Offline tests of lib/verify-sums.sh, the check that decides whether a release's SHA256SUMS
# is trusted. Throw-away builder keys are generated in a temporary GPG home; no network, no
# sudo, the user's own keyring is not touched.
#
#   tests/verify-test.sh
set -u
KIT=$(cd "$(dirname "$0")/.." && pwd)
V=$KIT/lib/verify-sums.sh
P=0 F=0
T=$(mktemp -d); trap 'gpgconf --homedir "$T/g" --kill all >/dev/null 2>&1; rm -rf "$T"' EXIT
export GNUPGHOME=$T/g; mkdir -m 0700 "$GNUPGHOME"
G() { gpg --batch --quiet --pinentry-mode loopback --passphrase '' "$@"; }
now=$(date +%s); past="$((now - 3 * 86400))"
# Builders: lead (the required signer), b1..b3, plus keys that must not count.
mk() {  # name [extra gpg options...]
  local n=$1; shift
  G "$@" --quick-generate-key "$n <$n@test.invalid>" ed25519 sign "${KEYEXP:-0}" 2>/dev/null
  gpg --batch --with-colons --list-keys "=$n <$n@test.invalid>" | awk -F: '/^fpr/{print $10; exit}' > "$T/$n.fpr"
}
for n in lead b1 b2 b3 unknown evil; do mk "$n"; done
KEYEXP=1d mk expired --faked-system-time "$past!"   # made 3 days ago, valid for one day
mk revoked
mkdir "$T/keys"
for n in lead b1 b2 b3 revoked expired; do G --export "$(cat "$T/$n.fpr")" > "$T/keys/$n.gpg"; done
printf 'aaaa  bitcoin-x.tar.gz\nbbbb  bitcoin-y.tar.gz\n' > "$T/SUMS"
sig() {  # signer... -> one .asc with a detached signature by each (like Knots' SHA256SUMS.asc)
  local s; : > "$T/asc"
  for s in "$@"; do
    case $s in
      expired) G --faked-system-time "$((past + 3600))!" -u "$(cat "$T/expired.fpr")" --armor --detach-sign -o - "$T/SUMS" >> "$T/asc" ;;
      *) G -u "$(cat "$T/$s.fpr")" --armor --detach-sign -o - "$T/SUMS" >> "$T/asc" ;;
    esac
  done
}
run() {  # min required -> exit status of verify-sums.sh; output in $T/out
  bash "$V" "$T/SUMS" "$T/asc" "$T/keys" "$1" "$2" > "$T/out" 2>&1; echo $?
}
ok() { if [ "$1" = "$2" ]; then echo "PASS: $3"; P=$((P + 1)); else echo "FAIL: $3 (got '$1', want '$2')"; sed 's/^/    /' "$T/out"; F=$((F + 1)); fi; }
has() { if grep -q "$1" "$T/out"; then echo "PASS:   $2"; P=$((P + 1)); else echo "FAIL:   $2"; sed 's/^/    /' "$T/out"; F=$((F + 1)); fi; }
# Revoke "revoked" after its signature exists: the key file in keys/ carries the revocation.
sig revoked; cp "$T/asc" "$T/asc.revoked"
# (gpg writes a revocation certificate for every new key; its first line is escaped with ":")
sed 's/^:-----/-----/' "$GNUPGHOME/openpgp-revocs.d/$(cat "$T/revoked.fpr").rev" > "$T/rev.asc"
G --import "$T/rev.asc" 2>/dev/null
G --export "$(cat "$T/revoked.fpr")" > "$T/keys/revoked.gpg"
gpg --batch --with-colons --show-keys "$T/keys/revoked.gpg" 2>/dev/null | grep -q '^pub:r:' \
  || { echo "setup: could not revoke the test key" >&2; exit 2; }

echo "--- accepted"
sig lead b1 b2;           ok "$(run 3 lead)" 0 "3 valid signatures including the required signer"
has '^good lead ' "the signers are listed by name"
sig lead b1 b2 b3;        ok "$(run 3 lead)" 0 "more signatures than required"
sig lead b1 b1 b2;        ok "$(run 3 lead)" 0 "a signer who signed twice counts once (3 distinct here)"
sig lead b1 b2 unknown;   ok "$(run 3 lead)" 0 "an extra signature by an unknown key is ignored"
has 'ignored' "  and reported as ignored"

echo "--- refused"
sig lead b1;              ok "$(run 3 lead)" 1 "too few signatures (2 of 3)"
sig lead b1 b1;           ok "$(run 3 lead)" 1 "a duplicate signature does not count twice (2 distinct of 3)"
sig b1 b2 b3;             ok "$(run 3 lead)" 1 "the required signer is missing"
has 'required signer lead' "  and named"
sig lead b1 unknown;      ok "$(run 3 lead)" 1 "an unknown key does not count towards the minimum"
sig lead b1 expired;      ok "$(run 3 lead)" 1 "an expired key does not count"
has 'EXPKEYSIG' "  (reported as expired)"
cp "$T/asc.revoked" "$T/asc"; sig_rev=$(cat "$T/asc"); sig lead b1; printf '%s\n' "$sig_rev" >> "$T/asc"
                          ok "$(run 3 lead)" 1 "a revoked key does not count"
has 'REVKEYSIG' "  (reported as revoked)"
# Substitution: a key that calls itself b2 (same user ID) but is not the pinned b2 key.
G --yes --quick-generate-key "b2 <b2@test.invalid>" ed25519 sign 0 2>/dev/null
fake=$(gpg --batch --with-colons --list-keys "=b2 <b2@test.invalid>" | awk -F: '/^fpr/{print $10}' | grep -vx "$(cat "$T/b2.fpr")" | head -1)
[ -n "$fake" ] || { echo "setup: could not make the substitute key" >&2; exit 2; }
: > "$T/asc"; for s in lead b1; do G -u "$(cat "$T/$s.fpr")" --armor --detach-sign -o - "$T/SUMS" >> "$T/asc"; done
G -u "$fake" --armor --detach-sign -o - "$T/SUMS" >> "$T/asc"
                          ok "$(run 3 lead)" 1 "a substitute key with the same name as a builder does not count"
has "unlisted key $fake\|ERRSIG" "  (its signature is ignored)"
sig lead b1 b2; cp "$T/SUMS" "$T/SUMS.orig"; sed -i 's/^aaaa/cccc/' "$T/SUMS"
                          ok "$(run 3 lead)" 1 "a modified SHA256SUMS fails every signature"
has 'BADSIG' "  (reported as bad signatures)"
cp "$T/SUMS.orig" "$T/SUMS"
sig lead b1 b2; G -u "$(cat "$T/evil.fpr")" --armor --detach-sign -o "$T/evil.asc" "$T/SUMS"; cp "$T/evil.asc" "$T/asc"
                          ok "$(run 1 '')" 1 "only an unlisted key signed: nothing counts, even with a minimum of 1"
: > "$T/asc";             ok "$(run 1 '')" 1 "no signatures at all"

echo "--- configuration errors"
sig lead b1 b2
cp "$T/keys/b1.gpg" "$T/keys/b1-again.gpg"; ok "$(run 3 lead)" 2 "the same key under two names is refused"
rm "$T/keys/b1-again.gpg"
                          ok "$(run 3 nobody)" 2 "a required signer without a key file is refused"
                          ok "$(run 0 lead)" 2 "a minimum of 0 is refused"

printf '\n%s passed, %s failed\n' "$P" "$F"; [ "$F" = 0 ]
