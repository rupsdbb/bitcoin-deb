#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Verify a Bitcoin Knots SHA256SUMS file against its detached signatures.
#
#   verify-sums.sh <SHA256SUMS> <SHA256SUMS.asc> <builder-keys-dir> <min> "<required names>"
#
# Each <name>.gpg in builder-keys-dir is one builder's public key. A signature counts for
# <name> when gpgv reports it valid (VALIDSIG) and its primary key is the primary key of
# <name>.gpg; expired, revoked or unknown keys, and bad signatures, do not count.
# Prints "good <name> <fingerprint>" per counted signature and "ignored ..." for the rest.
# Exit 0 if at least <min> builders signed and every required name is among them, else 1.
set -euo pipefail
SUMS=$1 ASC=$2 KEYS=$3 MIN=$4 REQUIRED=$5
[[ $MIN =~ ^[1-9][0-9]*$ ]] || { echo "MIN_SIGNATURES must be a positive number" >&2; exit 2; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# name <-> primary fingerprint, and one keyring of all of them
declare -A NAME_OF=()
for f in "$KEYS"/*.gpg; do
  n=$(basename "$f" .gpg)
  fpr=$(gpg --batch --with-colons --show-keys "$f" 2>/dev/null | awk -F: '/^pub/{p=1; next} p && /^fpr/{print $10; exit}')
  [[ $fpr =~ ^[0-9A-F]{40}$ ]] || { echo "$f: no usable key" >&2; exit 2; }
  [ -z "${NAME_OF[$fpr]:-}" ] || { echo "$f: same key as ${NAME_OF[$fpr]}" >&2; exit 2; }
  NAME_OF[$fpr]=$n
done
for n in $REQUIRED; do
  [ -f "$KEYS/$n.gpg" ] || { echo "required signer $n has no key in $KEYS" >&2; exit 2; }
done
mkdir -m 0700 "$T/g"
gpg --homedir "$T/g" --batch --quiet --import "$KEYS"/*.gpg 2>/dev/null
gpg --homedir "$T/g" --batch --export > "$T/keyring.gpg"

gpgv --status-fd 3 --keyring "$T/keyring.gpg" "$ASC" "$SUMS" 3>"$T/status" >/dev/null 2>&1 || true
declare -A GOOD=()
# gpgv reports each signature as NEWSIG, then GOODSIG, EXPSIG, EXPKEYSIG, REVKEYSIG, BADSIG or
# ERRSIG, and for a cryptographically valid one also VALIDSIG - also when the key has expired
# or was revoked. Only a GOODSIG with its VALIDSIG counts.
#   VALIDSIG <sig-key fpr> <date> <ts> <exp> <ver> <res> <pk-algo> <hash> <class> <primary fpr>
verdict=""
count() {  # the signature just finished
  [ -n "$verdict" ] || return 0
  case $verdict in
    GOODSIG\ *)
      if [ -z "$primary" ]; then echo "ignored: GOODSIG without VALIDSIG"
      elif [ -n "${NAME_OF[$primary]:-}" ]; then GOOD[${NAME_OF[$primary]}]=$primary
      else echo "ignored: valid signature by unlisted key $primary"; fi ;;
    *) echo "ignored: $verdict" ;;
  esac
  verdict=""; primary=""
}
primary=""
while read -r _ tag rest; do
  case $tag in
    NEWSIG) count ;;
    GOODSIG|EXPSIG|EXPKEYSIG|REVKEYSIG|BADSIG|ERRSIG) verdict="$tag $rest" ;;
    VALIDSIG) primary=${rest##* } ;;
  esac
done < "$T/status"
count

for n in $( ((${#GOOD[@]})) && printf '%s\n' "${!GOOD[@]}" | sort -f); do echo "good $n ${GOOD[$n]}"; done
ok=1
for n in $REQUIRED; do
  [ -n "${GOOD[$n]:-}" ] || { echo "missing: no valid signature by required signer $n" >&2; ok=0; }
done
[ "${#GOOD[@]}" -ge "$MIN" ] || { echo "only ${#GOOD[@]} valid builder signature(s); at least $MIN required" >&2; ok=0; }
[ "$ok" = 1 ]
