# SPDX-License-Identifier: GPL-3.0-or-later
# Write the provenance manifest of a built package (JSON, on stdout) from PROV_* variables
# set by build-bitcoin-deb.sh. Every published binary traces back through it to an upstream
# release, its checksums, the verified signers and the kit commit that built it.
import json, os

e = os.environ.get
signers = []
for line in e("PROV_SIGNED_BY", "").splitlines():
    if line.strip():
        name, fpr = line.split()
        signers.append({"name": name, "fingerprint": fpr})
manifest = {
    "format": "bitcoin-deb-provenance/1",
    "package": {
        "name": "bitcoin-knots",
        "version": e("PROV_DEB_VERSION"),
        "architecture": e("PROV_DEB_ARCH"),
        "distribution": e("PROV_DIST"),
        "file": e("PROV_DEB"),
        "sha256": e("PROV_DEB_SHA256"),
        "source_date_epoch": int(e("PROV_SOURCE_DATE_EPOCH")),
    },
    "upstream": {
        "release": e("PROV_VERSION"),
        "url": e("PROV_URL") + "/",
        "sha256sums_sha256": e("PROV_SUMS_SHA"),
        "binary_tarball": {"name": e("PROV_TARBALL"), "sha256": e("PROV_TARBALL_SHA")},
        "source_tarball": {"name": e("PROV_SOURCE_TARBALL"), "sha256": e("PROV_SOURCE_TARBALL_SHA")},
        "reviewed_in": "upstream-reviewed/releases",
    },
    "signatures": {
        "policy": {"min_signatures": int(e("PROV_MIN_SIGNATURES")),
                   "required_signers": e("PROV_REQUIRED_SIGNERS", "").split()},
        "verified_signers": signers,
        "builder_keys_commit": e("PROV_KEYS_COMMIT") or None,
        "builder_keys_source": "https://github.com/bitcoinknots/guix.sigs/tree/knots/builder-keys",
    },
    "build": {
        "kit_commit": e("PROV_KIT_COMMIT") or None,
        "inputs_sha256": e("PROV_FPR"),
    },
}
print(json.dumps(manifest, indent=2))
