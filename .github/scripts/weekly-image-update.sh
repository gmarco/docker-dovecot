#!/usr/bin/env bash
set -euo pipefail

image="ghcr.io/${GITHUB_REPOSITORY,,}"
candidate="weekly-candidate:${GITHUB_SHA}"
baseline_dir="${RUNNER_TEMP}/weekly-baseline"
mkdir -p "$baseline_dir"

inventory() {
  docker run --rm --entrypoint sh "$1" -c \
    "awk -F: -v prefix='$2' '/^P:/ { package=\$2 } /^V:/ { print prefix \":\" package \"=\" \$2 }' /lib/apk/db/installed | sort"
}

release_json="$(gh api "repos/${GITHUB_REPOSITORY}/releases?per_page=100" \
  --jq '[.[] | select(.draft == false and .prerelease == false) | select(any(.assets[]; .name == "package-inventory.txt" or .label == "package-inventory.txt"))] | first // empty')"
baseline_tag=""
has_manifest=false

if [[ -n "$release_json" ]]; then
  has_manifest=true
  baseline_tag="$(jq -r '.tag_name' <<<"$release_json")"
  asset_name="$(jq -r '.assets[] | select(.name == "package-inventory.txt" or .label == "package-inventory.txt") | .name' <<<"$release_json" | head -n1)"
  gh release download "$baseline_tag" \
    --repo "$GITHUB_REPOSITORY" \
    --pattern "$asset_name" \
    --dir "$baseline_dir"
  cp "$baseline_dir/$asset_name" "$RUNNER_TEMP/baseline.txt"
else
  baseline_tag="$FALLBACK_TAG"
  docker pull "${image}:${baseline_tag}"
  inventory "${image}:${baseline_tag}" runtime > "$RUNNER_TEMP/baseline.txt"
fi

build_args=()
external_ref=""
if [[ -n "${EXTERNAL_GIT_REPO:-}" ]]; then
  external_ref="$(git ls-remote "$EXTERNAL_GIT_REPO" HEAD | awk 'NR == 1 { print $1 }')"
  if [[ -z "$external_ref" ]]; then
    echo "Could not resolve HEAD for ${EXTERNAL_GIT_REPO}." >&2
    exit 1
  fi
  build_args+=(--build-arg "FTS_XAPIAN_COMMIT=$external_ref")
fi

if [[ -n "${BUILD_STAGE:-}" ]]; then
  docker build --pull --no-cache --target "$BUILD_STAGE" \
    --tag "${candidate}-builder" "${build_args[@]}" .
  inventory "${candidate}-builder" build > "$RUNNER_TEMP/build.txt"
fi

docker build --pull --no-cache --tag "$candidate" "${build_args[@]}" .
inventory "$candidate" runtime > "$RUNNER_TEMP/current.txt"
if [[ -n "${BUILD_STAGE:-}" ]]; then
  cat "$RUNNER_TEMP/build.txt" >> "$RUNNER_TEMP/current.txt"
fi
if [[ -n "$external_ref" ]]; then
  printf 'source:fts-xapian=%s\n' "$external_ref" >> "$RUNNER_TEMP/current.txt"
fi
sort -o "$RUNNER_TEMP/current.txt" "$RUNNER_TEMP/current.txt"

if [[ "$has_manifest" == true ]]; then
  cp "$RUNNER_TEMP/current.txt" "$RUNNER_TEMP/comparison.txt"
else
  inventory "$candidate" runtime > "$RUNNER_TEMP/comparison.txt"
fi

if cmp -s "$RUNNER_TEMP/baseline.txt" "$RUNNER_TEMP/comparison.txt"; then
  if [[ "$has_manifest" == false ]]; then
    cp "$RUNNER_TEMP/current.txt" "$RUNNER_TEMP/package-inventory.txt"
    gh release upload "$baseline_tag" \
      "$RUNNER_TEMP/package-inventory.txt" \
      --repo "$GITHUB_REPOSITORY"
    echo "Initial package inventory recorded on release ${baseline_tag}; no image update needed."
  else
    echo "No package version changes; nothing to publish."
  fi
  exit 0
fi

diff -u "$RUNNER_TEMP/baseline.txt" "$RUNNER_TEMP/comparison.txt" \
  > "$RUNNER_TEMP/package-changes.txt" || true

alpine_version="$(docker run --rm --entrypoint sh "$candidate" -c 'cat /etc/alpine-release')"
alpine_minor="$(cut -d. -f1-2 <<<"$alpine_version")"
app_version="$(awk -F'[:=]' -v package="$PRIMARY_PACKAGE" '$2 == package { print $3; exit }' \
  "$RUNNER_TEMP/current.txt")"
if [[ -z "$app_version" ]]; then
  echo "Could not find package version for ${PRIMARY_PACKAGE}." >&2
  exit 1
fi

inventory_hash="$(sha256sum "$RUNNER_TEMP/current.txt" | cut -c1-10)"
image_tag="alpine-${alpine_minor}-${app_version}-${inventory_hash}"

cat > "$RUNNER_TEMP/release-notes.md" <<EOF
Weekly dependency update.

Base image: Alpine ${alpine_version}
${PRIMARY_PACKAGE}: ${app_version}
Previous image tag: ${baseline_tag}

Package changes:
\`\`\`diff
$(cat "$RUNNER_TEMP/package-changes.txt")
\`\`\`
EOF

docker tag "$candidate" "${image}:${image_tag}"
docker push "${image}:${image_tag}"
cp "$RUNNER_TEMP/current.txt" "$RUNNER_TEMP/package-inventory.txt"

if gh release view "$image_tag" --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1; then
  gh release upload "$image_tag" "$RUNNER_TEMP/package-inventory.txt" \
    --repo "$GITHUB_REPOSITORY" --clobber
else
  gh release create "$image_tag" \
    --repo "$GITHUB_REPOSITORY" \
    --target "$GITHUB_SHA" \
    --title "$image_tag" \
    --notes-file "$RUNNER_TEMP/release-notes.md" \
    "$RUNNER_TEMP/package-inventory.txt"
fi

echo "Published ${image}:${image_tag} and created the matching GitHub Release."
