#!/usr/bin/env bash

set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
tag=${1:-}
output_dir=${2:-$repo_root/dist}

if [[ ! "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  printf 'usage: %s vX.Y.Z [output-directory]\n' "$0" >&2
  exit 2
fi

version=$(tr -d '[:space:]' <"$repo_root/VERSION")
if [ "$tag" != "v$version" ]; then
  printf 'tag %s does not match VERSION %s\n' "$tag" "$version" >&2
  exit 1
fi

case "$output_dir" in
  '' | / | . | .. | "$repo_root")
    printf 'refusing unsafe output directory: %s\n' "$output_dir" >&2
    exit 1
    ;;
esac
if [ "$(basename "$output_dir")" != dist ]; then
  printf 'output directory must be named dist: %s\n' "$output_dir" >&2
  exit 1
fi
mkdir -p "$(dirname "$output_dir")"
output_dir=$(cd "$(dirname "$output_dir")" && pwd -P)/dist
if [ "$(dirname "$output_dir")" = / ]; then
  printf 'refusing output directory directly under /: %s\n' "$output_dir" >&2
  exit 1
fi

rm -rf -- "$output_dir"
artifacts_dir=${CLAUDEX_COMPACTION_ARTIFACTS_DIR:-$repo_root/compaction/artifacts}
[ -d "$artifacts_dir" ] || {
  printf 'missing compaction artifacts: %s\n' "$artifacts_dir" >&2
  exit 1
}

mkdir -p "$output_dir" "$output_dir/.stage/bin" "$output_dir/.stage/deps" \
  "$output_dir/.stage/compaction/artifacts" "$output_dir/.stage/compaction/claude-plugin"

cp "$repo_root/bin/claudex" "$output_dir/.stage/bin/claudex"
cp "$repo_root/deps/cliproxyapi.lock" "$output_dir/.stage/deps/cliproxyapi.lock"
cp "$repo_root/VERSION" "$output_dir/.stage/VERSION"
cp -R "$artifacts_dir/." "$output_dir/.stage/compaction/artifacts/"
cp -R "$repo_root/compaction/claude-plugin/." "$output_dir/.stage/compaction/claude-plugin/"
chmod 755 "$output_dir/.stage/bin/claudex"
find "$output_dir/.stage/compaction/artifacts" -type f -exec chmod 755 {} +
find "$output_dir/.stage/compaction/claude-plugin" -type f -exec chmod 644 {} +
chmod 644 "$output_dir/.stage/deps/cliproxyapi.lock" "$output_dir/.stage/VERSION"

if tar --version 2>/dev/null | grep -q 'GNU tar'; then
  tar --format=ustar --sort=name --mtime='UTC 2020-01-01' --owner=0 --group=0 --numeric-owner \
    -czf "$output_dir/claudex-$tag.tar.gz" -C "$output_dir/.stage" .
else
  COPYFILE_DISABLE=1 tar -czf "$output_dir/claudex-$tag.tar.gz" -C "$output_dir/.stage" .
fi
cp "$repo_root/install.sh" "$output_dir/install.sh"
cp "$repo_root/VERSION" "$output_dir/VERSION"
chmod 755 "$output_dir/install.sh"

(
  cd "$output_dir"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum install.sh "claudex-$tag.tar.gz" VERSION >SHA256SUMS
  else
    shasum -a 256 install.sh "claudex-$tag.tar.gz" VERSION >SHA256SUMS
  fi
)

rm -rf -- "$output_dir/.stage"
printf 'created release assets in %s\n' "$output_dir"
