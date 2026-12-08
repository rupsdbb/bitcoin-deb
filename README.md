# bitcoin-deb

[![build](https://github.com/rupsdbb/bitcoin-deb/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/rupsdbb/bitcoin-deb/actions/workflows/build.yml)
[![Bitcoin Knots](https://img.shields.io/badge/Bitcoin_Knots-29.5.1.knots20260508-orange)](https://bitcoinknots.org/files/29.x/29.5.1.knots20260508/)

Build and publish a Debian package of [Bitcoin Knots](https://bitcoinknots.org) for your own
APT repository. The package holds Knots' **official release binaries, unchanged**: they are
reproducible Guix builds, and every build checks that their `SHA256SUMS` is signed by enough
of Knots' builders before anything is packaged.

```sh
cp config.env.example config.env && $EDITOR config.env       # once: set MAINTAINER
./build-bitcoin-deb.sh --check                               # preflight: newest release, signatures, review gate
./build-bitcoin-deb.sh                                       # build the newest release (this machine's architecture)
./publish-bitcoin-deb.sh --init --url file:///srv/apt/bitcoin \
    ~/bitcoin-deb-build/out/bitcoin-knots_*.deb              # first time: creates the repository
sudo cp /srv/apt/bitcoin/bitcoin.sources /etc/apt/sources.list.d/    # this machine as a client
sudo apt update && sudo apt install bitcoin-knots
```

Other machines use the repository over HTTP: see "Clients on other machines" below.

| Package | Architecture | Contents |
|---|---|---|
| `bitcoin-knots` | amd64 / arm64 (the build machine's) | `bitcoind`, `bitcoin-cli`, `bitcoin-wallet` in `/usr/bin`; manual pages; bash completion; `bitcoind.service` (user `bitcoin`, hardened); settings `/etc/bitcoin/bitcoin.conf`; data `/var/lib/bitcoind`. Provides `bitcoind`. |

Not packaged: `bitcoin-tx` and `bitcoin-util` (developer tools), `bitcoin-qt` (the GUI),
`test_bitcoin` and `libbitcoinconsensus`.

## Why release binaries, not a build from source

Knots' releases are built with Guix, reproducibly: independent builders compile the same
source, get the same bytes, and each signs the resulting `SHA256SUMS`. Repackaging those
exact binaries keeps that property: anyone can check that `/usr/bin/bitcoin*` are the files
the builders built and signed (check the release tarball against the signed `SHA256SUMS`,
then compare the programs in it with the installed ones, e.g. with `cmp`). A build
from source on the build machine would give a binary nobody else has checked. For that
reason the binaries are not stripped or relinked (Lintian's `binary-has-unneeded-section`
info notes and the static miniupnpc are the expected result).

## Requirements

- Debian 13 (trixie) on **amd64 or arm64**; build on each architecture you install on. The
  binaries need only glibc 2.34 or newer, so the package should also install on Debian 12
  (not tested).
- About 300 MB free for the workspace. A build takes about a minute plus the download
  (~65 MB: the binary and the source tarball).
- A user with working `sudo` (missing tools — `gnupg`, `gpgv`, `dpkg-dev`, `lintian`,
  `iproute2`… — are installed with `apt-get`; publishing writes with `sudo install`).
- Unprivileged user namespaces (`unshare -rn`): the smoke test runs bitcoind without network.
- Network access to bitcoinknots.org.

## config.env

| Setting | Meaning |
|---|---|
| `MAINTAINER` | name and address in the package's control file, changelog and copyright file (required) |
| `DIST` | Debian release named in the changelog and indexed by the repository; empty: the build machine's |
| `COPYRIGHT_YEARS` | year(s) for the packaging files' copyright |
| `FILES_URL` | Knots' release server (`https://bitcoinknots.org/files`) |
| `MIN_SIGNATURES` | how many builders must have signed `SHA256SUMS` (default 3) |
| `REQUIRED_SIGNERS` | builders who must be among them (default `luke-jr`, the Knots maintainer) |
| `WORKSPACE` | build workspace (default `~/bitcoin-deb-build`; `BITCOIN_DEB_WORKSPACE` or `--workspace` override it) |
| `WATCH_NOTIFY` | command that receives the release watcher's report on standard input |
| `REPO_KEY` | fingerprint of the repository's signing key (written by `publish-bitcoin-deb.sh --init`) |

## build-bitcoin-deb.sh

`build-bitcoin-deb.sh [VERSION] [--check] [--revision N] [--message TEXT] [--workspace DIR]
[--no-lintian] [--clean] [--accept-upstream] [--prune N]`

`VERSION` is a Knots release such as `29.5.1.knots20260508`; by default the newest one listed
on `FILES_URL` (the two newest major series are searched; release candidates are skipped).

| What | From | Verified by |
|---|---|---|
| `SHA256SUMS`, `SHA256SUMS.asc` | `<FILES_URL>/<major>.x/<VERSION>/` (fetched on every build: builders keep adding signatures) | signatures by at least `MIN_SIGNATURES` builder keys in `upstream-reviewed/builder-keys/`, including every `REQUIRED_SIGNERS` |
| `bitcoin-<VERSION>-<x86_64\|aarch64>-linux-gnu.tar.gz` | the same directory | its line in `SHA256SUMS` |
| `bitcoin-<VERSION>.tar.gz` (source: licence, upstream unit, bash completion) | the same directory | its line in `SHA256SUMS` |
| the release | `upstream-reviewed/releases` | one line per accepted release with the SHA-256 of its `SHA256SUMS`; must match on every build |

**Builder keys.** `upstream-reviewed/builder-keys/` holds the public key of every Knots Guix
builder, copied from [bitcoinknots/guix.sigs](https://github.com/bitcoinknots/guix.sigs/tree/knots/builder-keys)
(commit in `builder-keys/SOURCE`). A signature counts for a builder only when it is valid and
made by that file's key (or its subkey) and gpg reports it as good: signatures by expired or
revoked keys, bad signatures and keys not in the folder are reported and ignored, and a
builder who signed twice counts once (`tests/verify-test.sh` checks each of these). The build lists who signed; the names also go into
the changelog, `copyright` and `README.Debian` of the package.

**Review gate.** A release not yet in `upstream-reviewed/releases` stops the build (exit 3)
with the links to its files and release notes. Read them, then
`build-bitcoin-deb.sh <version> --accept-upstream` and commit `upstream-reviewed/` (and
`README.md`, whose release badge it updates when this is the newest release). A release
whose `SHA256SUMS` changed after it was accepted is refused outright, also with
`--accept-upstream`. The build also stops when one of these changed since the last review
(diff in `logs/upstream-drift.diff`): the licence (`COPYING`), upstream's
`contrib/init/bitcoind.service` (which `packaging/bitcoind.service` follows) or the binary
tarball's file list. These upstream files are recorded for the newest accepted release only:
accepting an older release (a rollback target, the start of the upgrade test) records it in
`releases` and leaves them as they are, and building it skips that comparison.

**Checks before packaging:** each program is an ELF binary of this architecture and reports
the expected version; `dpkg-shlibdeps` dependencies; the man pages' NAME line is the expected
help2man line (it is replaced by a real description for `whatis`); `systemd-analyze verify`
of the unit (shown, not fatal); `md5sums`; smoke test (libraries resolve, versions match;
bitcoind starts with the package's default `bitcoin.conf` on regtest in a network namespace,
the cookie is group-readable, a wallet mines 101 blocks, bitcoind stops cleanly); Lintian
with `-I --pedantic` (errors and warnings stop the build; info and pedantic tags are shown).
Overrides: `embedded-library libminiupnpc` (see above) and `initial-upload-closes-no-bugs`
(a private package closes no Debian bug; reported as unused, at info level, after revision 1).

**Output:** `out/bitcoin-knots_<version>-<rev>_<arch>.deb` with `.sha256` (written only after
every check passed; the publish script requires it), `.buildinfo` (release URL, tarball
checksums, signers), `.lintian` (the full Lintian report) and `.provenance.json`: the
upstream release and URL, the SHA-256 of `SHA256SUMS` and of both tarballs, every verified
signer with the full fingerprint of their key, the signature policy, the builder-key commit
(`builder-keys/SOURCE`), the kit commit that built it (`+dirty` if uncommitted changes went
in), the full input fingerprint and the package's SHA-256. With it, every package traces
back to a release, its checksums, the signers and the review (`upstream-reviewed/releases`
at that kit commit).

**Reproducible:** every timestamp in the package comes from its changelog entry, so the same
inputs give a byte-identical package. A new changelog entry is dated from `SOURCE_DATE_EPOCH`
when it is set (otherwise the current time): two builds of the same kit commit with the same
`SOURCE_DATE_EPOCH`, even in empty workspaces or on another machine, give the same `.deb`
(the provenance file records the value). A later revision also carries the earlier
changelog entries, which come from the workspace's `state/`.

**Versions:** release `29.5.1.knots20260508` → `29.5.1+knots20260508-1`. Debian revision: 1
for a new release, the same again if nothing changed, +1 for a rebuild with different inputs
(packaging, kit, `MAINTAINER`, `DIST`, or the set of builders whose signatures verify: their
names are in the package, and builders add signatures after a release). Changelog and state per architecture in `state/<arch>/` of the
workspace: **keep `state/`**, or a rebuild starts again at revision 1 and the repository
refuses the different file under a published name.

**Pruning:** `--prune N` keeps, after a successful build, the N most recently built releases in
the workspace (downloads in `cache/`, unpacked files in `build/`, their packages in `out/`) and
deletes the rest. The release watcher passes `--prune 2` unless given other build options.
`state/` and `logs/` are never pruned.

## publish-bitcoin-deb.sh

Adds checked `.deb` files to `/srv/apt/bitcoin` (`--repo`), signs and verifies the indexes,
never replaces a pool file with different content (unless `--replace`), and `--prune-pool N`
keeps N versions per architecture (N ≥ 2, so the previous version stays for a rollback; old
files go only after the new indexes are published). `--init` creates the layout and a
signing key (recorded as `REPO_KEY`; back it up: see "Signing key" below) and puts
`bitcoin.sources` and the public key in the repository root. See
`./publish-bitcoin-deb.sh --help`.

**Interrupted publishing.** New pool files are copied first, then the indexes, each also under
`by-hash/SHA256/` and `by-hash/SHA512/<checksum>`, and the signed `Release` files last
(`InRelease` last of all). Every file is written under a temporary `.new` name and renamed.
An apt client over HTTP fetches the indexes the `InRelease` it read names, by their checksum,
so if publishing stops at any point (a crash, a power cut) it still sees the old repository
or the new one, never a mix; the next publish removes the leftover `.new` files and
finishes. `tests/publish-test.sh` stops a publish after each stage and checks exactly that.
A `file://` source (the publishing machine itself) is the exception: apt reads its plain index
names, so between an interrupted publish and the next one `apt update` there reports a hash
mismatch.

## Signing key

The repository is signed with a GPG key in the publishing user's keyring (`REPO_KEY` in
`config.env`). `--init` generates it without a passphrase, so publishing can run unattended:
protect that account. It expires after 5 years.

**Back it up** once, and keep the file offline (an encrypted USB stick, a password manager);
it is the only copy of the private key:

```sh
gpg --armor --export-secret-keys <REPO_KEY> > bitcoin-repo-key.asc
```

Without it, publishing is refused, and a new key means giving every client a new key file
by hand.

**Restore** on a new or reinstalled publishing machine: copy the kit with its `config.env`,
then

```sh
gpg --import bitcoin-repo-key.asc
./publish-bitcoin-deb.sh --init --url <the URL clients use>   # installs the apt keyring here
```

Clients need nothing: the key is the same. (`tests/publish-test.sh` restores a backup into an
empty keyring and checks that an existing client accepts the result.)

**Expiry.** The publish script warns from 180 days before the key expires and refuses once it
has. Clients check expiry against their own copy of the public key, so extending it means
giving them the new copy before the old date:

```sh
gpg --quick-set-expire <REPO_KEY> 5y
./publish-bitcoin-deb.sh --init           # refreshes this machine's keyring and the key file in the repository
# on each client (the key file named in its bitcoin.sources, Signed-By:)
curl -fsSL http://<host>/bitcoin/bitcoin-archive-keyring.gpg | sudo tee /etc/apt/keyrings/bitcoin-archive-keyring.gpg >/dev/null
```

**A new key** (the old one lost or compromised) cannot be introduced without a break: the
publish script signs with one key, so clients stop accepting the repository until they have
fetched the new key file. Remove `REPO_KEY` from `config.env` and the old key file
(`/etc/apt/keyrings/bitcoin-archive-keyring.gpg`) on the publishing machine, run
`--init` (it makes a new key), and give every client the new key file as above: it replaces
the old key, so a client that has it no longer trusts the old one at all. Until a client has
it, that client still accepts anything the old key signs, which matters if the key was
stolen: update the clients first.

## Releasing a new version

```sh
./watch-bitcoin-releases.sh --check            # or: wait for the timer's report
./build-bitcoin-deb.sh 29.6.knots20270101      # stops for review: read the release notes
./build-bitcoin-deb.sh 29.6.knots20270101 --accept-upstream
git add upstream-reviewed README.md && git commit -m "Accept Bitcoin Knots 29.6.knots20270101"
./publish-bitcoin-deb.sh --prune-pool 2 ~/bitcoin-deb-build/out/bitcoin-knots_29.6+knots20270101-1_*.deb
```

On the arm64 machine: sync the kit (with the committed `upstream-reviewed/`), build, copy the
`.deb` and its `.sha256` to the repository host and publish them there. Revisions are counted
per architecture, so one release may be `-3` on amd64 and `-1` on arm64; apt compares versions
per architecture, so that is fine.

`watch-bitcoin-releases.sh` looks for a newer release on `FILES_URL`, builds it and never
publishes; since every new release stops for review, its usual report is "stopped for review"
with the command to run. A release is tried once (`--retry` to repeat), `--min-age HOURS`
waits until a release has been seen that long, `--notify CMD` (or `WATCH_NOTIFY`) sends the
report on, and options after `--` go to the build (default `--prune 2`). A daily systemd user
timer is in `systemd/` (it expects the kit in `~/bitcoin-deb`):

```sh
mkdir -p ~/.config/systemd/user && cp systemd/bitcoin-deb-watch.* ~/.config/systemd/user/
systemctl --user daemon-reload && systemctl --user enable --now bitcoin-deb-watch.timer
sudo loginctl enable-linger "$USER"    # run without a login session
```

## Clients on other machines

Serve the repository's parent directory (`/srv/apt`) over HTTP (nginx:
`location /bitcoin/ { alias /srv/apt/bitcoin/; }`), run
`publish-bitcoin-deb.sh --init --url http://<host>/bitcoin` once more (it prints the
client commands), then on each client:

```sh
curl -fsSL http://<host>/bitcoin/bitcoin.sources | sudo tee /etc/apt/sources.list.d/bitcoin.sources >/dev/null
K=$(sed -n 's/^Signed-By: *//p' /etc/apt/sources.list.d/bitcoin.sources)   # where apt expects the key
sudo install -d "$(dirname "$K")"
curl -fsSL "http://<host>/bitcoin/$(basename "$K")" | sudo tee "$K" >/dev/null
sudo apt update && sudo apt install bitcoin-knots
```

Fetch the key over a network you trust (or copy it out of band): plain HTTP does not
authenticate it.

## On the client

`apt install bitcoin-knots` creates the `bitcoin` system user, writes `/etc/bitcoin/bitcoin.conf`
(root:bitcoin 0640) if there is none, and enables and starts `bitcoind.service`, which begins
syncing mainnet into `/var/lib/bitcoind`. To choose settings first (another network, a data
disk, `prune`), write `/etc/bitcoin/bitcoin.conf` **before** installing: the package keeps an
existing file, and never changes it on upgrades (it is not a conffile).

- The data directory is set in `bitcoin.conf` (`datadir=`), not in the unit, so the tools
  need only `-conf`: `sudo adduser <you> bitcoin`, log in again, then
  `bitcoin-cli -conf=/etc/bitcoin/bitcoin.conf getblockchaininfo`.
- The RPC cookie is readable by the `bitcoin` group (`rpccookieperms=group`); other services
  (electrs, mempool…) get access by joining that group. On networks other than mainnet the
  cookie is in a subdirectory bitcoind creates 0700: `chmod 0750 /var/lib/bitcoind/<network>`.
- A data directory elsewhere needs a `ReadWritePaths=` drop-in (`systemctl edit bitcoind`):
  see `README.Debian`.
- Upgrades restart an enabled node; `systemctl disable --now bitcoind` is respected.
- `apt remove` stops the node and keeps settings and data; `apt purge` also removes
  `bitcoin.conf`. The data directory (block chain **and wallets**) and the `bitcoin` user are
  never removed by the package.

Details: `/usr/share/doc/bitcoin-knots/README.Debian`, `man bitcoind`.

## Rollback

```sh
apt list -a bitcoin-knots                       # versions the repository has
sudo apt install bitcoin-knots=<previous version>
```

Before going back across a major release, read Knots' release notes: a newer version may
have upgraded the block index or wallet format in a way the older one cannot read.

## GitHub Actions (amd64 and arm64)

`.github/workflows/build.yml` builds the package on GitHub's native amd64 and arm64 runners,
inside a `debian:trixie` container, so arm64 is checked without arm64 hardware. It runs the
same `build-bitcoin-deb.sh`, so it does the same checks: signatures, review gate, smoke test
and Lintian. Each package is then tested on Debian 13: on each runner a Debian 13 container
with systemd as PID 1 (`tests/debian13-systemd.Dockerfile`) runs `tests/package-test.sh`,
`tests/upgrade-test.sh`, `tests/publish-test.sh`, `tests/watch-test.sh` and
`tests/verify-test.sh`. It runs on
pushes to `main`, on pull requests, and by hand (Actions → build → Run workflow, optionally
with a version).

- Builds are dated from the kit commit (`SOURCE_DATE_EPOCH`), and the newest release is built
  a second time in an empty workspace: the two `.deb` files must be identical. The
  provenance file is shown in the log and kept with the package.
- It builds the newest release in `upstream-reviewed/releases`, so commit an accepted
  release first; a release that is not accepted stops at the review gate there too.
- The upgrade test starts from the accepted release before it, which the workflow builds as
  well. With only one release accepted it starts from the same release repacked as revision
  0 (`tests/make-older.sh`): that tests the package's upgrade path, but not a change of
  programs, and the run says so in a notice.
- The badges at the top of this README show the result of the latest run on `main` and the
  release it built. `--accept-upstream` updates the release badge when the accepted release
  is the newest one, and the workflow fails if the badge names another release, so the two
  always belong together.
- The packages are kept as workflow artifacts for 14 days. They are for checking, not for
  publishing: each run starts with an empty workspace, so its revision is always `-1` and its
  changelog and maintainer differ from your own builds (the maintainer is the repository
  owner's GitHub noreply address). Publish packages built with your own workspace.
- arm64 runners are free for public repositories; for a private one they need a paid plan.

## Tests

- `tests/watch-test.sh`: the release watcher, offline (a local directory tree in place of the
  release server and a stand-in build; no sudo, no network).
- `tests/verify-test.sh`: the signature check that decides whether a release is trusted,
  offline with throw-away keys: enough signatures with the required signer pass; too few,
  a missing required signer, keys that are unknown, expired, revoked or a substitute with a
  builder's name, a duplicate signature and a modified `SHA256SUMS` do not; a key listed
  under two names, a required signer without a key and a minimum of 0 are refused.
- `tests/publish-test.sh`: the publish script against a throw-away repository and apt keyring
  (sudo; signs with `REPO_KEY`, so run `publish-bitcoin-deb.sh --init` first): what it
  accepts and refuses, pruning, a publish stopped after each stage (apt over HTTP must still
  see a complete repository, and the next publish must finish it), and the signing key:
  backup, restore into an empty keyring, refusal without the key, and extending an expiring
  key.
- `tests/package-test.sh <deb>`: install (with a regtest `bitcoin.conf`, so nothing syncs),
  service, sandbox, cookie access for a group member, wallet and mining, reinstall while
  enabled and disabled, remove, purge, and a fresh installation's default `bitcoin.conf`.
  **Test machine only.**
- `tests/upgrade-test.sh <old.deb> <new.deb>`: an upgrade as a client sees it. Publishes the
  old package into a throw-away signed repository, installs it with apt, creates chain data,
  a wallet, an edit of `bitcoin.conf` and a systemd drop-in, publishes the new package and
  runs `apt-get upgrade`. Checks the version change, that the old version stays available,
  that data, wallet, settings and drop-in survive, that the service was restarted and runs
  the new program, `dpkg --verify`, and that no old file is left behind. **Test machine
  only.** `tests/make-older.sh <deb> <dir>` makes a revision-0 copy when no older release is
  built.
- `tests/debian13-systemd.Dockerfile`: a Debian 13 test machine with systemd, for running the
  tests above in a container (the workflow's; locally with docker or podman, see the file).

## Licence

The kit: GPL-3.0-or-later. Bitcoin Knots: MIT (its `COPYING` is in the package's `copyright`
file).
