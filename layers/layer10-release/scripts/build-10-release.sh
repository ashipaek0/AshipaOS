#!/usr/bin/env bash
# Layer 10: Release engineering for the A95X F3 Air image.
# Verification Class: BUILD (gzip + SHA-256 only; signing is scripts/ci-sign-artefacts.sh,
# the SBOM is scripts/ci-generate-sbom.sh)
#
# Consumes the raw Layer 2 image(s) and produces exactly what the CI signing,
# upload and release steps look for:
#   output/images/ashipaos-<target>-<date>.img.gz
#   output/images/SHA256SUMS-<target>
# It fails if there is no image: a release step that succeeds without an image
# is what previously let green runs upload nothing.
#
# The OTA update package (contracts/os-ota.md) is built by Layer 2
# (layers/layer2-image/scripts/build-image.sh's build_ota_package) from the
# exact same slot content as the image, so it is already in output/images/
# as ashipaos-<target>-<date>.pkg by the time this script runs; this just
# folds it into the checksums file alongside the image. ci-sign-artefacts.sh
# signs *.pkg the same way it signs the image, with no change needed there.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
IMAGES_DIR="${GITHUB_WORKSPACE:-$REPO_ROOT}/output/images"
DEFAULT_TARGET="a95x-f3-air"

log() { printf '[L10-RELEASE] %s\n' "$*"; }
error() { printf '[L10-RELEASE ERROR] %s\n' "$*" >&2; exit 1; }

target="${1:-$DEFAULT_TARGET}"
[[ "$target" == "$DEFAULT_TARGET" ]] || error "Only $DEFAULT_TARGET is supported (got: $target)"
[[ -d "$IMAGES_DIR" ]] || error "Layer 2 output directory not found: $IMAGES_DIR"

count=0
for img in "$IMAGES_DIR"/ashipaos-"${target}"-*.img; do
    [[ -f "$img" ]] || continue
    [[ -s "$img" ]] || error "Layer 2 image is empty: $img"
    log "Compressing $(basename "$img")"
    # -n: no name/timestamp in the gzip header, so the archive is reproducible.
    gzip -9 -n -c -- "$img" >"$img.gz.partial"
    gzip -t -- "$img.gz.partial" || error "gzip integrity check failed: $img"
    mv -f -- "$img.gz.partial" "$img.gz"
    count=$((count + 1))
done
(( count > 0 )) || error "no ashipaos-${target}-*.img found in $IMAGES_DIR; refusing to publish a release without an image"

(
    cd "$IMAGES_DIR"
    shopt -s nullglob
    pkgs=(ashipaos-"${target}"-*.pkg)
    sha256sum -- ashipaos-"${target}"-*.img.gz "${pkgs[@]}" >"SHA256SUMS-${target}"
    sha256sum --check --strict "SHA256SUMS-${target}"
)

if compgen -G "$IMAGES_DIR/ashipaos-${target}-*.pkg" >/dev/null; then
    log "OTA package(s): $(ls -1 "$IMAGES_DIR"/ashipaos-"${target}"-*.pkg | wc -l) found, included in checksums"
else
    log "OTA packages: none found in $IMAGES_DIR (Layer 2 build did not produce one)"
fi
log "Release artefacts ready in $IMAGES_DIR:"
ls -lh -- "$IMAGES_DIR"
