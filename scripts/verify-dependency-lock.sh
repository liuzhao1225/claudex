#!/usr/bin/env bash

set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
lock_file="$repo_root/deps/cliproxyapi.lock"
tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/claudex-lock.XXXXXX")
trap 'rm -rf "$tmp_dir"' EXIT

lock_get() {
  local key=$1
  awk -F= -v wanted="$key" '$1 == wanted { sub(/^[^=]*=/, ""); print; exit }' "$lock_file"
}

checksum_file() {
  local file=$1
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{print $1}'
  else
    shasum -a 256 "$file" | awk '{print $1}'
  fi
}

base_url=$(lock_get base_url)
version=$(lock_get version)

for target in darwin_aarch64 darwin_amd64 linux_aarch64 linux_amd64; do
  asset=$(lock_get "${target}_asset")
  expected=$(lock_get "${target}_sha256")
  destination="$tmp_dir/$asset"

  printf 'verifying CLIProxyAPI %s %s\n' "$version" "$target"
  curl --proto '=https' --tlsv1.2 -fL --retry 3 --retry-delay 1 \
    -o "$destination" "$base_url/$asset"
  actual=$(checksum_file "$destination")
  if [ "$actual" != "$expected" ]; then
    printf 'checksum mismatch for %s\nexpected: %s\nactual:   %s\n' "$asset" "$expected" "$actual" >&2
    exit 1
  fi

  archive_listing="$tmp_dir/$target.contents"
  tar -tzf "$destination" >"$archive_listing"
  if ! grep -qx 'cli-proxy-api' "$archive_listing"; then
    printf '%s does not contain cli-proxy-api at the archive root\n' "$asset" >&2
    exit 1
  fi
done

printf 'all locked CLIProxyAPI assets are valid\n'
