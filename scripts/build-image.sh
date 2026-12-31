#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# Build the KMBridge container image from a release directory. The image carries exactly the
# binaries listed in that directory's SHA256SUMS.
#
#   scripts/build-image.sh 2.1.0 --releases-dir DIR                      # build all platforms, push nothing
#   scripts/build-image.sh 2.1.0 --releases-dir DIR --load linux/arm64   # load one platform as kmbridge:2.1.0
#   scripts/build-image.sh 2.1.0 --releases-dir DIR --push               # push <repo>:2.1.0 (the publish-image
#                                                                        # workflow does this; a final GitHub
#                                                                        # release then points :2.1 and :latest
#                                                                        # at that image)
#
# Options:
#   --releases-dir DIR   directory that holds <version>/ with the packages and SHA256SUMS
#   --platforms LIST     comma-separated subset of linux/amd64,linux/arm64,linux/arm/v5
# Environment:
#   KMB_IMAGE_REPOS      space-separated image repositories (default: ghcr.io/km-bridge/kmbridge)
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELEASES_DIR=""
PLATFORMS="linux/amd64,linux/arm64,linux/arm/v5"
IMAGE_REPOS="${KMB_IMAGE_REPOS:-ghcr.io/km-bridge/kmbridge}"
PUSH=false
LOAD=""
VERSION=""

usage() { awk 'NR > 2 && /^#/ { sub(/^# ?/, ""); print; next } NR > 2 { exit }' "${BASH_SOURCE[0]}"; }
die() { echo "build-image: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --push) PUSH=true ;;
        --load) LOAD="${2:?--load needs a platform}"; shift ;;
        --releases-dir) RELEASES_DIR="${2:?--releases-dir needs a directory}"; shift ;;
        --platforms) PLATFORMS="${2:?--platforms needs a list}"; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) die "unknown option $1" ;;
        *) [ -z "$VERSION" ] || die "one version only"; VERSION="$1" ;;
    esac
    shift
done

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { usage; exit 2; }
[ -n "$RELEASES_DIR" ] || die "need --releases-dir"
[ -z "$LOAD" ] || [ "$PUSH" = false ] || die "--load and --push are separate runs"
[ -z "$LOAD" ] || PLATFORMS="$LOAD"

RELEASE="${RELEASES_DIR}/${VERSION}"
[ -f "${RELEASE}/SHA256SUMS" ] || die "no ${RELEASE}/SHA256SUMS"

# Docker platform → directory under bin/ (TARGETARCH + TARGETVARIANT) and the release's platform tag.
platform_dir() {
    case "$1" in
        linux/amd64) echo amd64 ;;
        linux/arm64) echo arm64 ;;
        linux/arm/v5) echo armv5 ;;
        *) die "unsupported platform $1" ;;
    esac
}
platform_tag() {
    case "$1" in
        linux/amd64) echo amd64 ;;
        linux/arm64) echo arm64 ;;
        linux/arm/v5) echo arm ;;
    esac
}

if command -v sha256sum > /dev/null; then
    (cd "$RELEASE" && sha256sum --quiet -c SHA256SUMS) || die "checksums in ${RELEASE} do not match"
else
    (cd "$RELEASE" && shasum -a 256 --quiet -c SHA256SUMS) || die "checksums in ${RELEASE} do not match"
fi

CONTEXT="$(mktemp -d)"
trap 'rm -rf "$CONTEXT"' EXIT
IFS=',' read -r -a PLATFORM_LIST <<< "$PLATFORMS"
for platform in "${PLATFORM_LIST[@]}"; do
    dir="$(platform_dir "$platform")"
    stem="kmbridge-${VERSION}-linux-$(platform_tag "$platform")"
    archive="${RELEASE}/${stem}.tar.gz"
    [ -f "$archive" ] || die "no ${archive}"
    grep -q "  ${stem}.tar.gz\$" "${RELEASE}/SHA256SUMS" || die "${stem}.tar.gz is not listed in SHA256SUMS"
    mkdir -p "${CONTEXT}/bin/${dir}"
    tar -xzf "$archive" -C "${CONTEXT}/bin/${dir}" --strip-components=1 "${stem}/kmbridge"
done
cp "${REPO_DIR}/docker/kmbridge-entry" "${CONTEXT}/kmbridge-entry"

TAGS=()
if [ -n "$LOAD" ]; then
    TAGS+=(--tag "kmbridge:${VERSION}")
else
    for repo in $IMAGE_REPOS; do
        TAGS+=(--tag "${repo}:${VERSION}")
    done
fi

OUTPUT=()
if [ "$PUSH" = true ]; then
    OUTPUT=(--push)
elif [ -n "$LOAD" ]; then
    OUTPUT=(--load)
fi

docker buildx build \
    --platform "$PLATFORMS" \
    --file "${REPO_DIR}/docker/Dockerfile" \
    --label "org.opencontainers.image.title=KMBridge" \
    --label "org.opencontainers.image.version=${VERSION}" \
    --label "org.opencontainers.image.source=https://github.com/km-bridge/kmbridge" \
    "${TAGS[@]}" \
    ${OUTPUT[@]+"${OUTPUT[@]}"} \
    "$CONTEXT"
