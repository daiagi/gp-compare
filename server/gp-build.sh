#!/usr/bin/env bash
# Build any Gray Paper commit into workspace/dist, in the same layout as the public archive
# (graypaper-<sha>.pdf, graypaper-<sha>.synctex.json, tex-<sha>/), so the reader can open it.
#
#   gp-build.sh v0.7.2          a tag
#   gp-build.sh 8c305b5         a commit
#   gp-build.sh main            a branch of gavofyork/graypaper
#   gp-build.sh pr/590          the head of a pull request
#   gp-build.sh pr/590-base     the commit that pull request branched from
#   gp-build.sh alice:fix-typo  a branch or commit on alice's fork (github.com/alice/graypaper)
#   gp-build.sh --resolve REF   print "<sha> <label>" without building
#   gp-build.sh --image         only build the TeX image (setup does this once)
#   gp-build.sh --text SHA      extract the text of a version built elsewhere (the public archive)
#
# Builds run in the TeX image from build-pdf.Dockerfile (built on first use).
set -euo pipefail

RESOLVE_ONLY= TEXT_ONLY=
if [ "${1:-}" = "--resolve" ]; then RESOLVE_ONLY=1; shift; fi
if [ "${1:-}" = "--text" ]; then TEXT_ONLY="${2:?usage: gp-build.sh --text SHA}"; set -- --image; fi
REF="${1:?usage: gp-build.sh [--resolve] <tag|sha|branch|pr/N|pr/N-base|owner:ref> | --image}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ARCHIVE="${GP_WORKSPACE:-$HERE/../workspace}"
GP="$ARCHIVE/graypaper"
DIST="$ARCHIVE/dist"

[ -d "$GP/.git" ] || git clone -q https://github.com/gavofyork/graypaper.git "$GP"
git -C "$GP" fetch -q origin '+refs/heads/*:refs/remotes/origin/*' --tags

case "$REF" in
  --image)
    SHA= LABEL=
    ;;
  pr/*)
    # GitHub's refs/pull/N/head can lag behind the PR, so take the head commit from the API and
    # fetch it from the branch it lives on (often a fork).
    N="${REF#pr/}"; N="${N%-base}"
    PR="$(curl -fsS ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} \
      "https://api.github.com/repos/gavofyork/graypaper/pulls/$N")" || { echo "no such pull request: #$N" >&2; exit 1; }
    HEAD="$(jq -r .head.sha <<<"$PR")"
    if ! git -C "$GP" cat-file -e "$HEAD^{commit}" 2>/dev/null; then
      git -C "$GP" fetch -q "$(jq -r '.head.repo.clone_url // empty' <<<"$PR")" "+refs/heads/$(jq -r .head.ref <<<"$PR"):refs/pr/$N" 2>/dev/null ||
        git -C "$GP" fetch -q origin "+refs/pull/$N/head:refs/pr/$N"
    fi
    git -C "$GP" cat-file -e "$HEAD^{commit}" 2>/dev/null || { echo "could not fetch the head of #$N ($HEAD)" >&2; exit 1; }
    if [ "${REF%-base}" != "$REF" ]; then
      SHA="$(git -C "$GP" merge-base "$HEAD" "origin/$(jq -r .base.ref <<<"$PR")")"
      LABEL="PR #$N base"
    else
      SHA="$HEAD"
      LABEL="PR #$N"
    fi
    ;;
  *:*)
    # A branch or commit on a GitHub fork of gavofyork/graypaper named graypaper: alice:fix-typo.
    OWNER="${REF%%:*}" BRANCH="${REF#*:}"
    [[ "$OWNER" =~ ^[A-Za-z0-9-]+$ ]] && git check-ref-format "refs/heads/$BRANCH" ||
      { echo "bad fork ref: $REF (expected owner:branch or owner:commit)" >&2; exit 1; }
    FORK="$(curl -fsS ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} \
      "https://api.github.com/repos/$OWNER/graypaper")" || { echo "no repository github.com/$OWNER/graypaper" >&2; exit 1; }
    [ "$(jq -r '.source.full_name // empty' <<<"$FORK")" = gavofyork/graypaper ] ||
      { echo "github.com/$OWNER/graypaper is not a fork of gavofyork/graypaper" >&2; exit 1; }
    [ "$(jq -r .size <<<"$FORK")" -le 200000 ] || { echo "github.com/$OWNER/graypaper is over 200 MB" >&2; exit 1; }
    # A branch, else a commit: a full sha is fetched, a short one must already be here.
    URL="$(jq -r .clone_url <<<"$FORK")"
    timeout 2m git -C "$GP" fetch -q "$URL" "+refs/heads/$BRANCH:refs/forks/$OWNER/$BRANCH" 2>/dev/null &&
      SHA="$(git -C "$GP" rev-parse "refs/forks/$OWNER/$BRANCH")" || {
      [[ "$BRANCH" =~ ^[0-9a-f]{40}$ ]] && timeout 2m git -C "$GP" fetch -q "$URL" "$BRANCH" 2>/dev/null
      SHA="$(git -C "$GP" rev-parse --verify -q "$BRANCH^{commit}")" ||
        { echo "no branch or commit $BRANCH on github.com/$OWNER/graypaper (give a commit as its full sha)" >&2; exit 1; }
    }
    LABEL="$REF"
    ;;
  *)
    # A branch, a tag or commit, or a version without its "v" (0.8.1 for v0.8.1).
    SHA=
    for candidate in "origin/$REF" "$REF" "v$REF"; do
      SHA="$(git -C "$GP" rev-parse --verify -q "$candidate^{commit}")" && break
    done
    [ -n "$SHA" ] || { echo "unknown version: $REF (expected a tag like v0.8.1, a branch, a commit, pr/N or pr/N-base)" >&2; exit 1; }
    LABEL="$REF"
    ;;
esac

if [ -n "$RESOLVE_ONLY" ]; then
  echo "$SHA $LABEL"
  exit 0
fi

# One build at a time: builds share the TeX image, the graypaper checkout and the intermediate files.
# Everything that writes to the disk below happens under this lock.
mkdir -p "$DIST"
progress() { [ -n "${SHA:-}" ] && echo "$1" > "$DIST/.progress-$SHA" || true; }
progress "waiting for another build to finish"
exec 9>"$ARCHIVE/.build.lock"
flock 9

# The image is tagged by its Dockerfile, so changing the Dockerfile builds a new one.
IMAGE="gp-compare-tex:$(sha256sum < "$HERE/build-pdf.Dockerfile" | cut -c1-12)"
IMAGE_FREE_GB=${IMAGE_FREE_GB:-10}   # a fresh image: the TeX packages take ~5 GB, and ~2 GB more while they unpack
BUILD_FREE_GB=${BUILD_FREE_GB:-2}    # one build is ~25 MB; keep room for logs and the OS

free_gb() { df --output=avail -BG "$DIST" | tail -1 | tr -dc 0-9; }

# Delete the least recently built versions (and cached public files) until enough space is free.
make_room() {
  while [ "$(free_gb)" -lt "$1" ]; do
    oldest="$( (ls -1tr "$DIST"/graypaper-*.pdf "$DIST"/.upstream-cache/graypaper-*.pdf 2>/dev/null || true) | head -1)"
    [ -n "$oldest" ] || { echo "only $(free_gb) GB free and nothing left to delete" >&2; exit 1; }
    sha="$(basename "$oldest" .pdf)"; sha="${sha#graypaper-}"
    dir="$(dirname "$oldest")"
    echo "low on disk: removing build $sha" >&2
    rm -rf "$dir/graypaper-$sha".* "$dir/tex-$sha"
  done
}

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  # Rebuilding on top of an existing image reuses its TeX layers and needs little space.
  progress "installing TeX (one time, about 15 minutes)"
  if docker images -q gp-compare-tex | grep -q .; then make_room "$BUILD_FREE_GB"; else make_room "$IMAGE_FREE_GB"; fi
  DOCKER_BUILDKIT=1 timeout 60m docker build -t "$IMAGE" -f "$HERE/build-pdf.Dockerfile" "$HERE" ||
    { docker builder prune -af >/dev/null 2>&1; exit 1; }
  docker images gp-compare-tex --format '{{.Repository}}:{{.Tag}}' | grep -vx "$IMAGE" | xargs -r docker rmi >/dev/null 2>&1 || true
  docker builder prune -af >/dev/null 2>&1  # the package downloads are not needed after the image exists
fi
# HOME persists between builds so TeX's font caches are built once, not on every build.
mkdir -p "$ARCHIVE/.home"
# The TeX comes from anyone with a fork or a pull request: no network, a read-only checkout.
RUN=(docker run --rm --network none --user "$(id -u):$(id -g)" -e HOME=/home/builder -v "$ARCHIVE/.home:/home/builder:z"
  -v "$HERE:/app/server:ro,z" -v "$HERE/../src:/app/src:ro,z" -v "$HERE/../package.json:/app/package.json:ro,z"
  -v "$GP:/workspace/graypaper:ro,z")

if [ -n "$TEXT_ONLY" ]; then
  [ -f "$DIST/graypaper-$TEXT_ONLY.text.json" ] && exit 0
  pdf="graypaper-$TEXT_ONLY.pdf"
  [ -f "$DIST/$pdf" ] || pdf=".upstream-cache/$pdf"
  [ -f "$DIST/$pdf" ] || curl -fsS --create-dirs -o "$DIST/$pdf" "https://gp.fluffylabs.dev/graypaper-$TEXT_ONLY.pdf"
  exec timeout 5m "${RUN[@]}" -v "$DIST:/workspace/dist:z" -e VERSION="$TEXT_ONLY" -e TEXT_FROM="/workspace/dist/$pdf" "$IMAGE"
fi
[ "$REF" = "--image" ] && exit 0

if [ ! -f "$DIST/graypaper-$SHA.pdf" ]; then
  make_room "$BUILD_FREE_GB"
  git -C "$GP" -c advice.detachedHead=false checkout -q --detach "$SHA"
  # The build sees only its own output directory, so it cannot write over other builds; only this
  # version's files are moved into dist.
  OUT="$ARCHIVE/.out"
  rm -rf "$OUT" && mkdir "$OUT"
  timeout 10m "${RUN[@]}" -v "$OUT:/workspace/dist:z" -v "$DIST/.progress-$SHA:/workspace/progress:z" -e VERSION="$SHA" "$IMAGE" ||
    { rm -rf "$OUT" "$DIST/.progress-$SHA"; exit 1; }
  rm -rf "$DIST/tex-$SHA"
  mv "$OUT/tex-$SHA" "$OUT/graypaper-$SHA".{synctex.json,text.json} "$DIST/"
  mv "$OUT/graypaper-$SHA.pdf" "$DIST/"  # last: a PDF marks the build complete
  rm -rf "$OUT" "$DIST/.progress-$SHA"
fi

echo "$SHA $LABEL"
