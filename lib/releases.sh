# SPDX-License-Identifier: GPL-3.0-or-later
# Release lookup on Bitcoin Knots' file server, shared by the build and the watcher.
# Sourced; needs curl and dpkg. The server lists directories as an HTML index:
#   <FILES_URL>/            29.x/ 28.x/ ...
#   <FILES_URL>/29.x/       29.5.1.knots20260508/ 29.5.knots20260508/ ...
# Release candidates (…rc1) and other names are ignored.

# Directory names linked from an index page.
_index_dirs() {  # url (file:// for tests: a local directory tree)
  if [[ $1 == file://* ]]; then
    find "${1#file://}" -mindepth 1 -maxdepth 1 -type d -printf '%f\n'; return
  fi
  curl -fsSL --max-time 60 --retry 3 "$1/" | grep -oE 'href="[^"?/][^"]*/"' | sed -E 's/^href="//; s#/"$##'
}

# 29.5.1.knots20260508 -> 29.5.1+knots20260508 (the package's upstream version)
deb_upstream() { local v=$1; echo "${v%%.knots*}+knots${v##*.knots}"; }

valid_release() { [[ $1 =~ ^[0-9]+(\.[0-9]+)+\.knots[0-9]{8}$ ]]; }

# Every release of the newest one or two major series, newest first.
list_releases() {  # files-url
  local url=$1 majors m
  # sed, not head: head stops reading early, and with pipefail the writer's SIGPIPE would
  # count as a failure.
  majors=$(_index_dirs "$url" | grep -E '^[0-9]+\.x$' | sort -t. -k1,1nr | sed -n 1,2p) || return 1
  [ -n "$majors" ] || return 1
  for m in $majors; do
    _index_dirs "$url/$m" | while read -r v; do if valid_release "$v"; then echo "$v"; fi; done
  done | while read -r v; do printf '%s %s\n' "$(deb_upstream "$v")" "$v"; done \
    | sort -u | python3 -I -c '
import functools, subprocess, sys
rows = [l.split() for l in sys.stdin if l.strip()]
def cmp(a, b):
    if a[0] == b[0]: return 0
    return -1 if subprocess.run(["dpkg", "--compare-versions", a[0], "lt", b[0]]).returncode == 0 else 1
for d, v in sorted(rows, key=functools.cmp_to_key(cmp), reverse=True):
    print(v)'
}

# Lines "<release> ..." on stdin, sorted oldest first by package version (Debian's order:
# 29.5.knots… is older than 29.5.1.knots…, which sort -V gets wrong).
sort_releases() {
  python3 -I -c '
import functools, subprocess, sys
def up(v): return v.split(".knots")[0] + "+knots" + v.split(".knots")[-1]
def cmp(a, b):
    x, y = up(a.split()[0]), up(b.split()[0])
    if x == y: return 0
    return -1 if subprocess.run(["dpkg", "--compare-versions", x, "lt", y]).returncode == 0 else 1
sys.stdout.write("".join(sorted((l for l in sys.stdin if l.strip()), key=functools.cmp_to_key(cmp))))'
}

# The newest release in an upstream-reviewed/releases file.
newest_accepted() { sort_releases < "$1" | sed -n '$s/ .*//p'; }

latest_release() {  # (the whole list is read first; see above)
  local all; all=$(list_releases "$1") || return 1
  sed -n 1p <<<"$all"
}

# <FILES_URL>/29.x/29.5.1.knots20260508
release_url() { echo "$1/${2%%.*}.x/$2"; }
