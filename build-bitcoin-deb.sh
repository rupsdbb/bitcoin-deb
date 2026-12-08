#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build a Debian package of Bitcoin Knots from its official, signed release binaries.
#
#   build-bitcoin-deb.sh [VERSION] [options]
#
# VERSION is a Knots release such as 29.5.1.knots20260508 (default: the newest one on
# FILES_URL). The package is for this machine's architecture (amd64 or arm64).
#
# Trust: the release's SHA256SUMS must carry valid signatures by at least MIN_SIGNATURES of
# the builder keys in upstream-reviewed/builder-keys/, including every REQUIRED_SIGNERS name
# (config.env), and the downloads must match it. A release not yet listed in
# upstream-reviewed/releases stops the build for review (exit 3), as does a change of the
# licence, upstream's systemd unit or the binary tarball's file list; a listed release whose
# SHA256SUMS changed is refused.
#
# Options:
#   --workspace DIR   work directory (default: $BITCOIN_DEB_WORKSPACE, else WORKSPACE)
#   --revision N      Debian revision (default: automatic, see below)
#   --message TEXT    extra changelog bullet (repeatable)
#   --no-lintian      skip the Lintian check
#   --clean           download and unpack this release again instead of using the cache
#   --check           preflight only: download, verify and compare upstream files
#   --accept-upstream after reviewing, record this release and the upstream files as reviewed
#   --prune N         afterwards keep only the N most recently built releases in the workspace
#                     (their downloads, unpacked files and packages in out/)
#
# Version: 29.5.1.knots20260508 -> 29.5.1+knots20260508-<revision>. Debian revision: 1 for
# a new release; the previous one again if nothing that goes into the package changed;
# previous+1 if the same release is rebuilt with different inputs (packaging, kit, settings,
# or the set of builders whose signatures verify).
set -euo pipefail

KIT=$(cd "$(dirname "$0")" && pwd)
ORIG_ARGS=("$@")
usage() { awk 'NR > 2 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit "${1:-0}"; }
for arg in "$@"; do case $arg in -h|--help) usage ;; esac; done
[ -f "$KIT/config.env" ] || { echo "missing $KIT/config.env: copy config.env.example to config.env and edit it" >&2; exit 2; }
# shellcheck source=config.env.example
. "$KIT/config.env"
case "${MAINTAINER:-}" in
  ""|*@example.org*) echo "set MAINTAINER in $KIT/config.env (it goes into the package)" >&2; exit 2 ;;
esac
FILES_URL=${FILES_URL:-https://bitcoinknots.org/files}; FILES_URL=${FILES_URL%/}
MIN_SIGNATURES=${MIN_SIGNATURES:-3}; REQUIRED_SIGNERS=${REQUIRED_SIGNERS-luke-jr}

VERSION=""; REVISION=""; MESSAGES=(); LINTIAN=1; CLEAN=0; CHECK_ONLY=0; ACCEPT=0; PRUNE=0
WS=${BITCOIN_DEB_WORKSPACE:-${WORKSPACE:-$HOME/bitcoin-deb-build}}
while [ $# -gt 0 ]; do
  case $1 in
    --workspace) WS=$2; shift 2 ;;
    --revision) REVISION=$2; shift 2 ;;
    --message) MESSAGES+=("$2"); shift 2 ;;
    --no-lintian) LINTIAN=0; shift ;;
    --clean) CLEAN=1; shift ;;
    --check) CHECK_ONLY=1; shift ;;
    --accept-upstream) ACCEPT=1; shift ;;
    --prune) PRUNE=$2; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "unknown option $1" >&2; usage 2 ;;
    *) [ -z "$VERSION" ] || usage 2; VERSION=${1#v}; shift ;;
  esac
done
[[ -z $REVISION || $REVISION =~ ^[1-9][0-9]*$ ]] || { echo "--revision must be a positive integer" >&2; exit 2; }
[[ $PRUNE =~ ^[0-9]+$ ]] || { echo "--prune takes a number" >&2; exit 2; }

DEB_ARCH=$(dpkg --print-architecture)
case $DEB_ARCH in
  amd64) TRIPLET=x86_64-linux-gnu;  ELF="x86-64" ;;
  arm64) TRIPLET=aarch64-linux-gnu; ELF="aarch64" ;;
  *) echo "unsupported architecture $DEB_ARCH (amd64 and arm64 are supported)" >&2; exit 2 ;;
esac
if [ -z "${DIST:-}" ]; then DIST=$(. /etc/os-release && echo "${VERSION_CODENAME:-}"); fi
[ -n "$DIST" ] || { echo "cannot tell the Debian release; set DIST in config.env" >&2; exit 2; }

NEED=(curl ca-certificates gnupg gpgv python3 dpkg-dev lintian util-linux iproute2 file binutils)
[ "$CHECK_ONLY" = 0 ] || NEED=(curl ca-certificates gnupg gpgv python3 dpkg-dev util-linux)
missing_packages() {
  local p
  for p in "${NEED[@]}"; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" || echo "$p"
  done
}

# Re-run in a clean environment and in a process group of our own. sudo, which may ask for a
# password, comes before that.
if [ -z "${BITCOIN_DEB_CLEAN_ENV:-}" ]; then
  mapfile -t missing < <(missing_packages)
  if [ ${#missing[@]} -gt 0 ]; then
    command -v sudo >/dev/null 2>&1 || { echo "missing build dependencies: ${missing[*]} (install them as root and re-run)" >&2; exit 1; }
    echo "installing build dependencies: ${missing[*]}"
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing[@]}" || {
      echo "could not install build dependencies (stale package lists? run: sudo apt-get update)" >&2; exit 1; }
  fi
  [ "$CHECK_ONLY" = 1 ] || unshare -rn true 2>/dev/null || { echo "unprivileged user namespaces are required (unshare -rn)" >&2; exit 1; }
  exec env -i BITCOIN_DEB_CLEAN_ENV=1 HOME="$HOME" USER="${USER:-$(id -un)}" LOGNAME="${LOGNAME:-$(id -un)}" \
    PATH=/usr/sbin:/usr/bin:/sbin:/bin LANG=C.UTF-8 TERM="${TERM:-dumb}" \
    ${BITCOIN_DEB_WORKSPACE:+BITCOIN_DEB_WORKSPACE="$BITCOIN_DEB_WORKSPACE"} \
    ${SOURCE_DATE_EPOCH:+SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH"} \
    setsid --wait bash "$KIT/$(basename "$0")" "${ORIG_ARGS[@]}"
fi
trap 'trap - INT TERM HUP; echo "interrupted; stopping all build processes" >&2; kill -TERM 0 2>/dev/null; exit 130' INT TERM HUP
# SOURCE_DATE_EPOCH from the environment dates a new changelog entry (and so every timestamp
# in the package); without it the entry gets the current time. Two builds of the same inputs
# with the same SOURCE_DATE_EPOCH, even in empty workspaces, give identical packages.
ENTRY_EPOCH=${SOURCE_DATE_EPOCH:-}; unset SOURCE_DATE_EPOCH
[[ -z $ENTRY_EPOCH || $ENTRY_EPOCH =~ ^[0-9]+$ ]] || { echo "SOURCE_DATE_EPOCH must be a number of seconds" >&2; exit 2; }

mkdir -p "$WS"; WS=$(cd "$WS" && pwd -P)
mkdir -p "$WS"/{cache,build,stage,out,state/"$DEB_ARCH",logs}
exec 9>"$WS/.lock"; flock -n 9 || { echo "another build is running in $WS" >&2; exit 1; }
export HOME=$WS/xdg/home XDG_CONFIG_HOME=$WS/xdg/config XDG_CACHE_HOME=$WS/xdg/cache
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME"
export TMPDIR=$WS/tmp; mkdir -p "$TMPDIR"; find "$TMPDIR" -mindepth 1 -maxdepth 1 -mmin +1440 -exec rm -rf {} +
printf '%s\n' 'connect-timeout = 20' 'speed-limit = 1024' 'speed-time = 60' 'retry = 3' 'retry-delay = 5' > "$HOME/.curlrc"
LOG=$WS/logs/build-$(date +%Y%m%d-%H%M%S).log
exec > >(tee -a "$LOG") 2>&1
T0=$(date +%s)
step() { printf '\n=== [%s +%ss] %s\n' "$(date +%T)" "$(( $(date +%s) - T0 ))" "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
review() { printf 'STOPPED FOR REVIEW: %s\n' "$*" >&2; exit 3; }
STATE=$WS/state/$DEB_ARCH
REVIEWED=$KIT/upstream-reviewed
PINS=$REVIEWED/releases
# shellcheck source=lib/releases.sh
. "$KIT/lib/releases.sh"

step "Host prerequisites"
mapfile -t missing < <(missing_packages)
[ ${#missing[@]} -eq 0 ] || die "build dependencies still missing: ${missing[*]}"
echo "building for $DEB_ARCH, $DIST"

# ----------------------------------------------------------------------------- release
if [ -z "$VERSION" ]; then
  step "Newest release on $FILES_URL"
  VERSION=$(latest_release "$FILES_URL") || die "cannot list the releases on $FILES_URL (network?)"
  [ -n "$VERSION" ] || die "no release found on $FILES_URL"
fi
valid_release "$VERSION" || die "'$VERSION' does not look like a Knots release (e.g. 29.5.1.knots20260508)"
UPSTREAM=$(deb_upstream "$VERSION")
KNOTS_VERSION=${VERSION%%.knots*}
URL=$(release_url "$FILES_URL" "$VERSION")
TARBALL=bitcoin-$VERSION-$TRIPLET.tar.gz
SOURCE_TARBALL=bitcoin-$VERSION.tar.gz
echo "Bitcoin Knots $VERSION -> package version $UPSTREAM; $URL/"

step "Download"
DL=$WS/cache/$VERSION
[ "$CLEAN" = 0 ] || rm -rf "$DL" "$WS/build/$VERSION-$DEB_ARCH" "$WS/build/$VERSION-source"
mkdir -p "$DL"
# The signature files are fetched on every build: builders keep adding signatures.
for f in SHA256SUMS SHA256SUMS.asc; do
  curl -fsSL -o "$DL/$f.part" "$URL/$f" || die "cannot download $URL/$f"
  mv -f "$DL/$f.part" "$DL/$f"
done
sum_of() { awk -v f="$1" '$2 == f || $2 == "*" f { print $1 }' "$DL/SHA256SUMS"; }
for f in "$TARBALL" "$SOURCE_TARBALL"; do
  want=$(sum_of "$f")
  [[ $want =~ ^[0-9a-f]{64}$ ]] || die "SHA256SUMS lists no $f"
  if [ -f "$DL/$f" ] && [ "$(sha256sum < "$DL/$f" | cut -d' ' -f1)" = "$want" ]; then
    echo "cached: $f"; continue
  fi
  echo "downloading $f"
  curl -fsSL -o "$DL/$f.part" "$URL/$f" || die "cannot download $URL/$f"
  [ "$(sha256sum < "$DL/$f.part" | cut -d' ' -f1)" = "$want" ] || { rm -f "$DL/$f.part"; die "$f does not match SHA256SUMS"; }
  mv -f "$DL/$f.part" "$DL/$f"
done

step "Signatures (at least $MIN_SIGNATURES builders${REQUIRED_SIGNERS:+, including $REQUIRED_SIGNERS})"
out=$(bash "$KIT/lib/verify-sums.sh" "$DL/SHA256SUMS" "$DL/SHA256SUMS.asc" "$REVIEWED/builder-keys" \
        "$MIN_SIGNATURES" "$REQUIRED_SIGNERS" 2>&1) || { echo "$out"; die "SHA256SUMS of $VERSION is not signed as required"; }
echo "$out"
SIGNERS=$(awk '$1 == "good" { print $2 }' <<<"$out" | paste -sd' ')
SIGNERS_COUNT=$(wc -w <<<"$SIGNERS")
SIGNED_BY=$(awk '$1 == "good" { print $2, $3 }' <<<"$out" | LC_ALL=C sort)   # name and key, for the fingerprint
SUMS_SHA=$(sha256sum < "$DL/SHA256SUMS" | cut -d' ' -f1)
for f in "$TARBALL" "$SOURCE_TARBALL"; do
  [ "$(sha256sum < "$DL/$f" | cut -d' ' -f1)" = "$(sum_of "$f")" ] || die "$f does not match SHA256SUMS"
done
echo "$TARBALL and $SOURCE_TARBALL match SHA256SUMS ($SUMS_SHA)"

# ----------------------------------------------------------------------------- unpack
BLD=$WS/build/$VERSION-$DEB_ARCH
SRCX=$WS/build/$VERSION-source
if [ ! -e "$BLD/.done" ] || [ "$(cat "$BLD/.done")" != "$(sum_of "$TARBALL")" ]; then
  rm -rf "$BLD"; mkdir -p "$BLD.part"
  tar -xzf "$DL/$TARBALL" -C "$BLD.part" --strip-components=1 --no-same-owner
  sum_of "$TARBALL" > "$BLD.part/.done"; rm -rf "$BLD"; mv "$BLD.part" "$BLD"
fi
if [ ! -e "$SRCX/.done" ] || [ "$(cat "$SRCX/.done")" != "$(sum_of "$SOURCE_TARBALL")" ]; then
  rm -rf "$SRCX" "$SRCX.part"; mkdir -p "$SRCX.part"
  tar -xzf "$DL/$SOURCE_TARBALL" -C "$SRCX.part" --strip-components=1 --no-same-owner \
    "bitcoin-$VERSION/COPYING" "bitcoin-$VERSION/contrib/init/bitcoind.service" "bitcoin-$VERSION/contrib/completions/bash" \
    || die "$SOURCE_TARBALL lacks COPYING, contrib/init or contrib/completions/bash"
  sum_of "$SOURCE_TARBALL" > "$SRCX.part/.done"; mv "$SRCX.part" "$SRCX"
fi
touch "$BLD" "$SRCX"

# ----------------------------------------------------------------------------- review gate
step "Review gate"
if [ "$ACCEPT" = 1 ]; then
  touch "$PINS"
  old=$(awk -v v="$VERSION" '$1 == v { print $2 }' "$PINS")
  [ -z "$old" ] || [ "$old" = "$SUMS_SHA" ] || die "release $VERSION was reviewed with SHA256SUMS $old, now $SUMS_SHA: refusing"
  { awk -v v="$VERSION" '$1 != v' "$PINS"; echo "$VERSION $SUMS_SHA"; } | sort_releases > "$PINS.new"; mv -f "$PINS.new" "$PINS"
  # The snapshot of upstream files belongs to the newest accepted release: accepting an older
  # one (a rollback target, an upgrade baseline) must not replace it.
  if [ "$(newest_accepted "$PINS")" = "$VERSION" ]; then
    bash "$KIT/lib/drift.sh" snapshot "$SRCX" "$BLD" "$REVIEWED"
    echo "recorded release $VERSION and its upstream files as reviewed in $REVIEWED (commit it)"
  else
    echo "recorded release $VERSION as reviewed in $PINS (commit it); the upstream files stay those of the newest release, $(newest_accepted "$PINS")"
  fi
  # The README's release badge follows the newest accepted release (what CI builds).
  bash "$KIT/lib/badge.sh" update "$KIT" || echo "warning: could not update the README's release badge" >&2
fi
pinned=$(awk -v v="$VERSION" '$1 == v { print $2 }' "$PINS" 2>/dev/null || true)
if [ -z "$pinned" ]; then
  review "release $VERSION is not yet reviewed. Read its release notes and what changed:
  $URL/
  https://github.com/bitcoinknots/bitcoin/releases
then run: build-bitcoin-deb.sh $VERSION --accept-upstream   and commit upstream-reviewed/"
fi
[ "$pinned" = "$SUMS_SHA" ] || die "release $VERSION was reviewed with SHA256SUMS $pinned, now $SUMS_SHA (replaced upstream): refusing"
echo "release $VERSION reviewed (SHA256SUMS $SUMS_SHA)"
NEWEST=$(newest_accepted "$PINS")
if [ "$VERSION" != "$NEWEST" ]; then
  echo "an older accepted release (the newest is $NEWEST): the upstream-file comparison applies to the newest only"
elif ! bash "$KIT/lib/drift.sh" compare "$REVIEWED" "$SRCX" "$BLD" > "$WS/logs/upstream-drift.diff"; then
  cat "$WS/logs/upstream-drift.diff"
  review "the licence, upstream's bitcoind.service or the release's file list changed since the last
  review (diff above, also in $WS/logs/upstream-drift.diff). Check packaging/ and this script
  against it, then re-run with --accept-upstream and commit upstream-reviewed/."
else
  echo "licence, upstream unit and file list match the reviewed copies"
fi
if [ "$CHECK_ONLY" = 1 ]; then step "Preflight passed (--check)"; exit 0; fi

# ----------------------------------------------------------------------------- binaries
step "Binaries"
# Shipped programs. Not shipped: bitcoin-tx and bitcoin-util (developer tools), bitcoin-qt,
# test_bitcoin and libbitcoinconsensus.
PROGRAMS=(bitcoind bitcoin-cli bitcoin-wallet)
for p in "${PROGRAMS[@]}"; do
  [ -f "$BLD/bin/$p" ] || die "the release has no bin/$p"
  file -b "$BLD/bin/$p" | grep -q "ELF 64-bit.*$ELF" || die "bin/$p is not a $DEB_ARCH program"
  [ -f "$BLD/share/man/man1/$p.1" ] || die "the release has no manual page for $p"
done
"$BLD/bin/bitcoind" -version | sed -n 1p | grep -qF "v$KNOTS_VERSION.knots" || die "bitcoind -version does not report $KNOTS_VERSION.knots…"
"$BLD/bin/bitcoind" -version | sed -n 1p
TD=$(mktemp -d); mkdir "$TD/debian"; printf 'Source: bitcoin-knots\n\nPackage: bitcoin-knots\nArchitecture: %s\n' "$DEB_ARCH" > "$TD/debian/control"
SHLIBS=$(cd "$TD" && dpkg-shlibdeps -O "${PROGRAMS[@]/#/$BLD/bin/}" 2>"$WS/logs/shlibdeps.log" | sed -n 's/^shlibs:Depends=//p')
rm -rf "$TD"
[ -n "$SHLIBS" ] || die "dpkg-shlibdeps produced no dependencies (see $WS/logs/shlibdeps.log)"
echo "Depends: $SHLIBS"

# ----------------------------------------------------------------------------- revision & changelog
step "Version and changelog"
# The signers count too: their names go into the changelog, copyright and README.Debian, and
# builders add signatures after a release, so a later rebuild may list more of them.
FPR=$( { echo "$VERSION $DEB_ARCH $DIST $(sum_of "$TARBALL") $(sum_of "$SOURCE_TARBALL")"; echo "depends $SHLIBS"
         echo "$SIGNED_BY"
         printf '%s\n' "MAINTAINER=$MAINTAINER" "COPYRIGHT_YEARS=${COPYRIGHT_YEARS:-}"
         grep -v '^[[:space:]]*#' "$KIT/build-bitcoin-deb.sh"
         cd "$KIT" && find packaging lib/smoke-test.sh -type f -print0 | sort -z | xargs -0 sha256sum; } | sha256sum | cut -d' ' -f1)
LAST_UPSTREAM=""; LAST_REVISION=""; LAST_FPR=""
[ -f "$STATE/last.env" ] && . "$STATE/last.env"
if [ -n "$REVISION" ]; then :
elif [ -z "$LAST_UPSTREAM" ] || [ "$UPSTREAM" != "$LAST_UPSTREAM" ]; then REVISION=1
elif [ "$FPR" = "$LAST_FPR" ]; then REVISION=$LAST_REVISION
else REVISION=$((LAST_REVISION + 1)); fi
DEB_VERSION=$UPSTREAM-$REVISION
if [ -n "$LAST_UPSTREAM" ] && dpkg --compare-versions "$DEB_VERSION" lt "$LAST_UPSTREAM-$LAST_REVISION"; then
  die "$DEB_VERSION is older than the last build $LAST_UPSTREAM-$LAST_REVISION in this workspace"
fi
if [ "$DEB_VERSION" = "$LAST_UPSTREAM-$LAST_REVISION" ] && [ "$FPR" != "$LAST_FPR" ]; then
  die "the inputs changed since $DEB_VERSION was built; use --revision $((LAST_REVISION + 1)) or leave --revision out"
fi
if [ ${#MESSAGES[@]} -gt 0 ] && [ "$DEB_VERSION" = "$LAST_UPSTREAM-$LAST_REVISION" ]; then
  die "--message needs a new changelog entry, but nothing changed since $DEB_VERSION; add --revision $((REVISION + 1))"
fi
echo "package version $DEB_VERSION (inputs $FPR; last build ${LAST_UPSTREAM:-none}${LAST_REVISION:+-$LAST_REVISION})"

bullet() { printf '%s\n' "$*" | fold -s -w 74 | sed -e 's/ *$//' -e '1s/^/  * /' -e '2,$s/^/    /'; }
CHANGELOG=$(mktemp)
if [ "$DEB_VERSION" = "$LAST_UPSTREAM-$LAST_REVISION" ]; then
  cp "$STATE/changelog" "$CHANGELOG"
else
  {
    echo "bitcoin-knots ($DEB_VERSION) $DIST; urgency=medium"; echo
    if [ -z "$LAST_UPSTREAM" ]; then
      bullet "Initial package of Bitcoin Knots $VERSION from the official release binaries ($TARBALL)."
    elif [ "$UPSTREAM" != "$LAST_UPSTREAM" ]; then
      bullet "New upstream release $VERSION."
    else
      bullet "Rebuild of $VERSION with updated packaging or signatures."
    fi
    bullet "SHA256SUMS signed by $SIGNERS_COUNT builders: $SIGNERS."
    for m in "${MESSAGES[@]}"; do bullet "$m"; done
    # The entry must be dated after the one before it (Lintian rejects an entry without a new
    # date), also when SOURCE_DATE_EPOCH is older: one second after it, still deterministic.
    epoch=${ENTRY_EPOCH:-$(date +%s)}
    if [ -f "$STATE/changelog" ]; then
      prev=$(dpkg-parsechangelog -l "$STATE/changelog" -S Timestamp)
      [ "$epoch" -gt "$prev" ] || epoch=$((prev + 1))
    fi
    echo; echo " -- $MAINTAINER  $(if [ -n "$ENTRY_EPOCH" ]; then LC_ALL=C date -R -u -d "@$epoch"; else date -R -d "@$epoch"; fi)"
    if [ -f "$STATE/changelog" ]; then echo; cat "$STATE/changelog"; fi
  } > "$CHANGELOG"
fi
dpkg-parsechangelog -l "$CHANGELOG" -S Version | grep -qx "$DEB_VERSION" || die "changelog does not parse"
long=$(sed -n '1,/^ -- /p' "$CHANGELOG" | awk '!/^ -- / && length > 80 { print NR ": " $0 }')
[ -z "$long" ] || die "changelog lines longer than 80 characters (Lintian rejects them):
$long"
sed -n '1,/^ -- /p' "$CHANGELOG"
SOURCE_DATE_EPOCH=$(dpkg-parsechangelog -l "$CHANGELOG" -S Timestamp); export SOURCE_DATE_EPOCH

subst() {  # template -> stdout, failing on unresolved @PLACEHOLDERS@
  python3 -I - "$1" <<'PYEOF'
import os, re, sys
s = open(sys.argv[1]).read()
s = re.sub(r"@([A-Z][A-Z0-9_]*)@", lambda m: os.environ.get("TPL_" + m.group(1), m.group(0)), s)
left = sorted(set(re.findall(r"@[A-Z][A-Z0-9_]*@", s)))
if left:
    sys.exit(f"{sys.argv[1]}: unresolved {left}")
sys.stdout.write(s)
PYEOF
}
SIGNERS_WRAPPED=$(printf '%s\n' "$SIGNERS" | sed 's/ /, /g' | fold -s -w 70 | sed -e 's/ *$//' -e '2,$s/^/ /')
for v in DEB_VERSION DEB_ARCH MAINTAINER COPYRIGHT_YEARS KNOTS_VERSION TARBALL SOURCE_TARBALL SIGNERS_COUNT; do
  export "TPL_$v=${!v:-}"
done
export TPL_RELEASE_URL=$URL TPL_SIGNERS=$SIGNERS_WRAPPED
TPL_MIT_LICENSE=$(sed -e 's/^[[:space:]]*$/./' -e 's/^/ /' "$SRCX/COPYING"); export TPL_MIT_LICENSE

# ----------------------------------------------------------------------------- stage
step "Assembling the package"
ST=$WS/stage/bitcoin-knots
rm -rf "$ST"; mkdir -p "$ST/DEBIAN"
D=$ST/usr/share/doc/bitcoin-knots
install -d -m 0755 "$ST/usr/bin" "$ST/usr/share/man/man1" "$ST/usr/share/bash-completion/completions" \
  "$D/examples" "$ST/usr/share/lintian/overrides"
# Upstream's manual pages (help2man) say only "manual page for <program>" in NAME, which
# whatis/apropos cannot use: that line gets a real description.
declare -A WHATIS=([bitcoind]="Bitcoin Knots full node daemon"
  [bitcoin-cli]="command-line RPC client for a Bitcoin Knots node"
  [bitcoin-wallet]="offline Bitcoin Knots wallet tool")
for p in "${PROGRAMS[@]}"; do
  install -m 0755 "$BLD/bin/$p" "$ST/usr/bin/$p"
  # (the pages of a release x.y name it x.y.0: 29.5.knots… -> v29.5.0.knots…)
  name_re="$p \\\\- manual page for $p v${KNOTS_VERSION//./\\.}(\\.0)?\\.knots${VERSION##*.knots}"
  grep -qxE "$name_re" "$BLD/share/man/man1/$p.1" \
    || die "the NAME line of $p.1 is not the expected help2man line (upstream changed its manual pages)"
  sed -E "s/^$name_re\$/$p \\\\- ${WHATIS[$p]}/" "$BLD/share/man/man1/$p.1" \
    | gzip -9n > "$ST/usr/share/man/man1/$p.1.gz"
done
for p in "${PROGRAMS[@]}"; do   # upstream has completion for bitcoind and bitcoin-cli only
  c=$SRCX/contrib/completions/bash/$p.bash
  [ ! -f "$c" ] || install -m 0644 "$c" "$ST/usr/share/bash-completion/completions/$p"
done
[ -f "$ST/usr/share/bash-completion/completions/bitcoin-cli" ] || die "no bash completion for bitcoin-cli in the source"
install -D -m 0644 "$KIT/packaging/bitcoind.service" "$ST/usr/lib/systemd/system/bitcoind.service"
install -D -m 0644 "$KIT/packaging/bitcoin.conf" "$ST/usr/share/bitcoin-knots/bitcoin.conf"
install -m 0755 "$KIT"/packaging/DEBIAN/{postinst,prerm,postrm} "$ST/DEBIAN/"
subst "$KIT/packaging/doc/copyright.in" > "$D/copyright"
subst "$KIT/packaging/doc/README.Debian.in" > "$D/README.Debian"
gzip -9n -c "$CHANGELOG" > "$D/changelog.Debian.gz"
gzip -9n -c "$BLD/bitcoin.conf" > "$D/examples/bitcoin.conf.gz"
install -m 0644 "$KIT/packaging/doc/lintian-overrides" "$ST/usr/share/lintian/overrides/bitcoin-knots"
find "$ST" -type d -exec chmod 0755 {} +
find "$ST" -type f ! -path "$ST/usr/bin/*" ! -path "$ST/DEBIAN/*" -exec chmod 0644 {} +

export TPL_SHLIBS=$SHLIBS TPL_INSTALLED_SIZE
TPL_INSTALLED_SIZE=$(find "$ST" -path "$ST/DEBIAN" -prune -o \( -type f -printf '%s\n' -o -printf '1\n' \) | awk '{ s += int(($1 + 1023) / 1024) } END { print s }')
subst "$KIT/packaging/control.in" > "$ST/DEBIAN/control"
(cd "$ST" && find . -path ./DEBIAN -prune -o -type f -printf '%P\0' | LC_ALL=C sort -z | xargs -0 md5sum) > "$ST/DEBIAN/md5sums"
grep -E '^(Version|Installed-Size|Depends):' "$ST/DEBIAN/control"
if command -v systemd-analyze >/dev/null; then
  ua=$(systemd-analyze verify "$ST/usr/lib/systemd/system/bitcoind.service" 2>&1 \
       | grep -v -E -e ': Command /usr/bin/bitcoind is not executable: No such file or directory$' \
                     -e ": Command 'man bitcoind\\(1\\)' failed with code [0-9]+$" || true)
  if [ -n "$ua" ]; then echo "systemd-analyze verify (not fatal):"; sed 's/^/  /' <<<"$ua"; else echo "systemd-analyze verify: unit OK"; fi
fi

step "Smoke test"
bash "$KIT/lib/smoke-test.sh" "$ST" "$KNOTS_VERSION" || die "smoke test failed"

# ----------------------------------------------------------------------------- package
step "Building the package"
INC=$WS/out/.incoming
rm -rf "$INC"; mkdir -p "$INC"
DEB=bitcoin-knots_${DEB_VERSION}_$DEB_ARCH.deb
find "$ST" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
dpkg-deb --root-owner-group -Zxz --build "$ST" "$INC/$DEB" >/dev/null
dpkg-deb --fsys-tarfile "$INC/$DEB" >/dev/null || die "$DEB does not read back completely"
{ echo "bitcoin-knots $DEB_VERSION"; echo "release $URL/"
  echo "tarball $TARBALL $(sum_of "$TARBALL")"; echo "source_tarball $SOURCE_TARBALL $(sum_of "$SOURCE_TARBALL")"
  echo "sha256sums $SUMS_SHA"; echo "signed_by $SIGNERS"; echo "inputs $FPR"
  echo "built $(date -R) on $DIST"; } > "$INC/$DEB.buildinfo"
if [ "$LINTIAN" = 1 ]; then
  step "Lintian"
  rc=0; lintian -I --pedantic --tag-display-limit 0 "$INC/$DEB" > "$INC/$DEB.lintian" 2>&1 || rc=$?
  if [ "$rc" -gt 1 ] && ! grep -qE '^[EWIPXCO]: ' "$INC/$DEB.lintian"; then
    tail -5 "$INC/$DEB.lintian"; die "Lintian did not run (exit $rc); the package stays in $INC"
  fi
  if grep -qE '^[EW]: ' "$INC/$DEB.lintian"; then
    grep -E '^[EW]: ' "$INC/$DEB.lintian"
    cp "$INC/$DEB.lintian" "$WS/out/"; rm -rf "$INC"
    die "Lintian reported errors/warnings (see $WS/out/$DEB.lintian); package removed, state not updated"
  fi
  if grep -qE '^[IP]: ' "$INC/$DEB.lintian"; then echo "Lintian: no errors or warnings; info/pedantic:"
    grep -E '^[IP]: ' "$INC/$DEB.lintian" | sed 's/^\(I: bitcoin-knots: unused-override initial-upload-closes-no-bugs.*\)$/\1  (expected after revision 1)/'
  else echo "Lintian: clean (-I --pedantic)"; fi
fi
(cd "$INC" && sha256sum "$DEB") > "$INC/$DEB.sha256"
# Provenance manifest. The kit commit is "<commit>+dirty" when uncommitted changes went into
# the build, and empty when the kit is not a git checkout.
KIT_COMMIT=""
if command -v git >/dev/null && git -C "$KIT" -c safe.directory="$KIT" rev-parse HEAD >/dev/null 2>&1; then
  KIT_COMMIT=$(git -C "$KIT" -c safe.directory="$KIT" rev-parse HEAD)
  [ -z "$(git -C "$KIT" -c safe.directory="$KIT" status --porcelain --untracked-files=no)" ] || KIT_COMMIT+="+dirty"
fi
PROV_DEB=$DEB PROV_DEB_SHA256=$(cut -d' ' -f1 "$INC/$DEB.sha256") PROV_DEB_VERSION=$DEB_VERSION PROV_DEB_ARCH=$DEB_ARCH \
PROV_DIST=$DIST PROV_SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH PROV_VERSION=$VERSION PROV_URL=$URL PROV_SUMS_SHA=$SUMS_SHA \
PROV_TARBALL=$TARBALL PROV_TARBALL_SHA=$(sum_of "$TARBALL") PROV_SOURCE_TARBALL=$SOURCE_TARBALL \
PROV_SOURCE_TARBALL_SHA=$(sum_of "$SOURCE_TARBALL") PROV_SIGNED_BY=$SIGNED_BY PROV_MIN_SIGNATURES=$MIN_SIGNATURES \
PROV_REQUIRED_SIGNERS=$REQUIRED_SIGNERS PROV_KEYS_COMMIT=$(sed -nE 's/.*at commit ([0-9a-f]{40}).*/\1/p' "$REVIEWED/builder-keys/SOURCE") \
PROV_KIT_COMMIT=$KIT_COMMIT PROV_FPR=$FPR \
  python3 -I "$KIT/lib/provenance.py" > "$INC/$DEB.provenance.json" || die "could not write the provenance manifest"
mv -f "$INC/$DEB".* "$INC/$DEB" "$WS/out/"
rmdir "$INC"

# ----------------------------------------------------------------------------- state
cp "$CHANGELOG" "$STATE/changelog"; rm -f "$CHANGELOG"
printf 'LAST_UPSTREAM=%s\nLAST_REVISION=%s\nLAST_FPR=%s\nLAST_RELEASE=%s\n' \
  "$UPSTREAM" "$REVISION" "$FPR" "$VERSION" > "$STATE/last.env"
rm -rf "$ST"
if [ "$PRUNE" -gt 0 ]; then
  step "Pruning to the $PRUNE newest releases"
  mapfile -t OLD < <(ls -1dt "$WS"/cache/*/ 2>/dev/null | tail -n +$((PRUNE + 1)))
  for d in "${OLD[@]}"; do
    v=$(basename "$d"); echo "removing $v"
    rm -rf "$WS/cache/$v" "$WS/build/$v"-*
    rm -f "$WS/out/bitcoin-knots_$(deb_upstream "$v")-"*
  done
fi
step "Done"
echo "  $WS/out/$DEB"
