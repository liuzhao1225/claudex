#!/usr/bin/env bash

set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
output_root=${1:-$repo_root/compaction/artifacts}
os=${GOOS:-$(go env GOOS)}
arch=${GOARCH:-$(go env GOARCH)}

case "$os" in
  darwin | linux) ;;
  *)
    printf 'unsupported compaction target OS: %s\n' "$os" >&2
    exit 1
    ;;
esac
case "$arch" in
  arm64) target_arch=aarch64 ;;
  amd64) target_arch=amd64 ;;
  *)
    printf 'unsupported compaction target architecture: %s\n' "$arch" >&2
    exit 1
    ;;
esac

if [ "$(go env GOOS)" != "$os" ] || [ "$(go env GOARCH)" != "$arch" ]; then
  printf 'the CLIProxyAPI plugin must be built natively for %s/%s\n' "$os" "$arch" >&2
  exit 1
fi

target="${os}_${target_arch}"
destination="$output_root/$target"
rm -rf -- "$destination"
mkdir -p "$destination"

(
  cd "$repo_root/compaction"
  CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o "$destination/claudex-compact" ./cmd/claudex-compact
  case "$os" in
    darwin) plugin_name=claudex-compaction.dylib ;;
    linux) plugin_name=claudex-compaction.so ;;
  esac
  CGO_ENABLED=1 go build -trimpath -buildmode=c-shared -ldflags='-s -w' -o "$destination/$plugin_name" ./plugin
  rm -f "$destination/claudex-compaction.h"
)
chmod 755 "$destination/claudex-compact" "$destination"/claudex-compaction.*
printf 'built compaction artifacts in %s\n' "$destination"
