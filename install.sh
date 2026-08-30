#!/usr/bin/env bash

# Thin, versioned bootstrap for Claudex. It installs only Claudex-owned files,
# then runs the interactive setup unless CLAUDEX_INSTALL_ONLY=1 is set.

set -euo pipefail

CLAUDEX_VERSION="0.2.0"
CLAUDEX_REPOSITORY="liuzhao1225/claudex"

: "${HOME:?HOME must be set}"

BIN_DIR="${CLAUDEX_BIN_DIR:-$HOME/.local/bin}"
DATA_DIR="${CLAUDEX_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/claudex}"
STATE_DIR="${CLAUDEX_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/claudex}"
BIN_DIR=$(printf '%s' "$BIN_DIR" | sed 's://*:/:g; s:/$::')
DATA_DIR=$(printf '%s' "$DATA_DIR" | sed 's://*:/:g; s:/$::')
STATE_DIR=$(printf '%s' "$STATE_DIR" | sed 's://*:/:g; s:/$::')
LOCK_DEST="$DATA_DIR/deps/cliproxyapi.lock"
CPA_PLUGIN_DIR="$DATA_DIR/cliproxyapi/plugins"
CLAUDE_PLUGIN_DIR="$DATA_DIR/claude-plugin/claudex-compaction"
VERSION_DEST="$DATA_DIR/VERSION"
SHELL_RC_RECORD="$DATA_DIR/shell-rc"
INSTALL_ONLY="${CLAUDEX_INSTALL_ONLY:-0}"
OWNERSHIP_MARKER_NAME=".claudex-owned"
OWNERSHIP_MARKER_VALUE="claudex-owned-v1"

info() {
  printf 'claudex installer: %s\n' "$*"
}

warn() {
  printf 'claudex installer: warning: %s\n' "$*" >&2
}

die() {
  printf 'claudex installer: error: %s\n' "$*" >&2
  exit 1
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

validate_managed_path() {
  label=$1
  path=$2
  case "$path" in
    /*) ;;
    *) die "$label must be an absolute path: $path" ;;
  esac
  case "$path" in
    / | "$HOME" | *'/../'* | *'/./'* | *'//'* | */.. | */.) die "unsafe $label: $path" ;;
  esac
  [ "$(basename "$path")" = claudex ] || die "$label must end in /claudex: $path"
}

validate_managed_paths() {
  validate_managed_path "data directory" "$DATA_DIR"
  validate_managed_path "state directory" "$STATE_DIR"
  [ "$DATA_DIR" != "$STATE_DIR" ] || die "data and state directories must be distinct"
  case "$DATA_DIR/" in "$STATE_DIR/"*) die "managed directories must not overlap" ;; esac
  case "$STATE_DIR/" in "$DATA_DIR/"*) die "managed directories must not overlap" ;; esac
}

mark_owned_dir() {
  directory=$1
  marker="$directory/$OWNERSHIP_MARKER_NAME"
  if [ -d "$directory" ] && [ ! -f "$marker" ]; then
    if find "$directory" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null | grep -q .; then
      die "refusing to adopt non-empty unmanaged directory: $directory"
    fi
  fi
  mkdir -p "$directory"
  printf '%s\n' "$OWNERSHIP_MARKER_VALUE" >"$marker.tmp.$$"
  chmod 600 "$marker.tmp.$$"
  mv -f "$marker.tmp.$$" "$marker"
  chmod 700 "$directory" 2>/dev/null || true
}

checksum_file() {
  file=$1
  if command_exists shasum; then
    shasum -a 256 "$file" | awk '{print $1}'
  elif command_exists sha256sum; then
    sha256sum "$file" | awk '{print $1}'
  else
    return 1
  fi
}

target_for() {
  os=$1
  arch=$2
  case "$os" in
    Darwin) os=darwin ;;
    Linux) os=linux ;;
    *) return 1 ;;
  esac
  case "$arch" in
    arm64 | aarch64) arch=aarch64 ;;
    x86_64 | amd64) arch=amd64 ;;
    *) return 1 ;;
  esac
  printf '%s_%s\n' "$os" "$arch"
}

release_checksum_matches() {
  sums=$1
  file=$2
  name=$(basename "$file")
  expected=$(awk -v wanted="$name" '$2 == wanted || $2 == "*" wanted { print $1; exit }' "$sums")
  [ -n "$expected" ] || return 1
  actual=$(checksum_file "$file" || true)
  [ "$actual" = "$expected" ]
}

download_file() {
  url=$1
  destination=$2
  curl --proto '=https' --tlsv1.2 -fL --retry 3 --retry-delay 1 -o "$destination" "$url"
}

preflight() {
  case "$(uname -s)" in
    Darwin | Linux) ;;
    *) die "unsupported operating system: $(uname -s); v0.1 supports macOS and Linux" ;;
  esac

  case "$(uname -m)" in
    arm64 | aarch64 | x86_64 | amd64) ;;
    *) die "unsupported CPU architecture: $(uname -m)" ;;
  esac

  for dependency in curl tar; do
    command_exists "$dependency" || die "$dependency is required"
  done
  checksum_file /dev/null >/dev/null 2>&1 || die "shasum or sha256sum is required"

  if ! command_exists claude; then
    printf '%s\n' "Claude Code is required before installing Claudex." >&2
    printf '%s\n' "Official instructions: https://code.claude.com/docs/en/installation" >&2
    printf '%s\n' "macOS/Linux: curl -fsSL https://claude.ai/install.sh | bash" >&2
    exit 1
  fi

  if ! command_exists codex; then
    warn "Codex CLI was not found. Claudex OAuth can continue without it."
    warn "Official instructions: https://github.com/openai/codex"
    warn "macOS/Linux: curl -fsSL https://chatgpt.com/codex/install.sh | sh"
  fi
}

copy_atomically() {
  local source_file=$1
  local destination=$2
  local mode=$3
  local destination_dir
  local tmp
  destination_dir=$(dirname "$destination")
  mkdir -p "$destination_dir"
  tmp="$destination.tmp.$$"
  cp "$source_file" "$tmp"
  chmod "$mode" "$tmp"
  mv -f "$tmp" "$destination"
}

shell_rc_file() {
  local shell_name
  shell_name=$(basename "${SHELL:-}")
  case "$shell_name" in
    zsh) printf '%s\n' "$HOME/.zshrc" ;;
    bash)
      if [ "$(uname -s)" = Darwin ]; then
        printf '%s\n' "$HOME/.bash_profile"
      else
        printf '%s\n' "$HOME/.bashrc"
      fi
      ;;
    *) return 1 ;;
  esac
}

path_block_is_valid() {
  local rc=$1
  awk '
    $0 == "# >>> claudex >>>" { starts++; if (inside) invalid=1; inside=1; next }
    $0 == "# <<< claudex <<<" { ends++; if (!inside) invalid=1; inside=0; next }
    END { exit !(!invalid && !inside && starts == 1 && ends == 1) }
  ' "$rc"
}

record_shell_rc() {
  local rc=$1
  printf '%s\n' "$rc" >"$SHELL_RC_RECORD.tmp.$$"
  chmod 600 "$SHELL_RC_RECORD.tmp.$$"
  mv -f "$SHELL_RC_RECORD.tmp.$$" "$SHELL_RC_RECORD"
}

ensure_path() {
  local rc marker_start marker_end backup tmp needs_blank escaped
  rc=$(shell_rc_file || true)
  marker_start='# >>> claudex >>>'
  marker_end='# <<< claudex <<<'
  if [ -n "$rc" ] && [ -f "$rc" ] && grep -Fq "$marker_start" "$rc"; then
    path_block_is_valid "$rc" || die "shell configuration contains an incomplete Claudex PATH block: $rc"
    record_shell_rc "$rc"
    return 0
  fi

  case ":$PATH:" in
    *":$BIN_DIR:"*) return 0 ;;
  esac

  if [ -z "$rc" ]; then
    warn "$BIN_DIR is not on PATH; add it to your shell configuration"
    return 0
  fi

  mkdir -p "$(dirname "$rc")"
  if [ -f "$rc" ]; then
    backup="$rc.claudex.bak.$(date +%Y%m%d%H%M%S)"
    cp "$rc" "$backup"
    info "backed up shell configuration to $backup"
  fi

  tmp="$rc.claudex.tmp.$$"
  if [ -f "$rc" ]; then
    cp "$rc" "$tmp"
    chmod "$(stat -f '%Lp' "$rc" 2>/dev/null || stat -c '%a' "$rc")" "$tmp" 2>/dev/null || true
  else
    : >"$tmp"
    chmod 600 "$tmp"
  fi

  needs_blank=false
  [ ! -s "$tmp" ] || needs_blank=true
  {
    [ "$needs_blank" != true ] || printf '\n'
    printf '%s\n' "$marker_start"
    if [ "$BIN_DIR" = "$HOME/.local/bin" ]; then
      printf 'export PATH="%s/.local/bin:%s"\n' "\$HOME" "\$PATH"
    else
      escaped=$(printf '%s' "$BIN_DIR" | sed 's/[\\"$`]/\\&/g')
      printf 'export PATH="%s:%s"\n' "$escaped" "\$PATH"
    fi
    printf '%s\n' "$marker_end"
  } >>"$tmp"
  path_block_is_valid "$tmp" || {
    rm -f "$tmp"
    die "failed to create a complete Claudex PATH block"
  }
  mv -f "$tmp" "$rc"
  record_shell_rc "$rc"
  info "added $BIN_DIR to PATH in $rc"
}

install_bundle() {
  bundle_root=$1
  [ -f "$bundle_root/bin/claudex" ] || die "release bundle is missing bin/claudex"
  [ -f "$bundle_root/deps/cliproxyapi.lock" ] || die "release bundle is missing the CLIProxyAPI lock"
  [ -f "$bundle_root/VERSION" ] || die "release bundle is missing VERSION"
  target=$(target_for "$(uname -s)" "$(uname -m)") || die "unsupported platform: $(uname -s)/$(uname -m)"
  artifact_root="$bundle_root/compaction/artifacts/$target"
  [ -f "$artifact_root/claudex-compact" ] || die "release bundle is missing the $target compaction helper"
  case "$target" in
    darwin_*) plugin_source="$artifact_root/claudex-compaction.dylib" ;;
    linux_*) plugin_source="$artifact_root/claudex-compaction.so" ;;
  esac
  [ -f "$plugin_source" ] || die "release bundle is missing the $target CLIProxyAPI plugin"
  [ -f "$bundle_root/compaction/claude-plugin/.claude-plugin/plugin.json" ] || die "release bundle is missing Claude plugin metadata"
  [ -f "$bundle_root/compaction/claude-plugin/hooks/hooks.json" ] || die "release bundle is missing Claude compaction hooks"
  bundle_version=$(tr -d '[:space:]' <"$bundle_root/VERSION")
  [ "$bundle_version" = "$CLAUDEX_VERSION" ] || die "release bundle version mismatch"

  umask 077
  mkdir -p "$BIN_DIR"
  mark_owned_dir "$DATA_DIR"
  mark_owned_dir "$STATE_DIR"
  mkdir -p "$DATA_DIR/deps" "$CPA_PLUGIN_DIR" "$CLAUDE_PLUGIN_DIR/.claude-plugin" "$CLAUDE_PLUGIN_DIR/hooks" "$CLAUDE_PLUGIN_DIR/bin"
  chmod 700 "$DATA_DIR/deps" "$CPA_PLUGIN_DIR" "$DATA_DIR/claude-plugin" "$CLAUDE_PLUGIN_DIR" \
    "$CLAUDE_PLUGIN_DIR/.claude-plugin" "$CLAUDE_PLUGIN_DIR/hooks" "$CLAUDE_PLUGIN_DIR/bin" 2>/dev/null || true

  copy_atomically "$bundle_root/bin/claudex" "$BIN_DIR/claudex" 755
  copy_atomically "$bundle_root/deps/cliproxyapi.lock" "$LOCK_DEST" 600
  copy_atomically "$bundle_root/VERSION" "$VERSION_DEST" 600
  copy_atomically "$artifact_root/claudex-compact" "$CLAUDE_PLUGIN_DIR/bin/claudex-compact" 700
  copy_atomically "$plugin_source" "$CPA_PLUGIN_DIR/$(basename "$plugin_source")" 700
  copy_atomically "$bundle_root/compaction/claude-plugin/.claude-plugin/plugin.json" \
    "$CLAUDE_PLUGIN_DIR/.claude-plugin/plugin.json" 600
  copy_atomically "$bundle_root/compaction/claude-plugin/hooks/hooks.json" \
    "$CLAUDE_PLUGIN_DIR/hooks/hooks.json" 600
}

main() {
  validate_managed_paths
  if [ "$INSTALL_ONLY" != 1 ]; then
    preflight
  fi

  tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/claudex-install.XXXXXX") || die "cannot create temporary directory"
  trap 'rm -rf "$tmp_dir"' EXIT HUP INT TERM

  if [ -n "${CLAUDEX_SOURCE_DIR:-}" ]; then
    bundle_root=$CLAUDEX_SOURCE_DIR
  else
    release_tag="v$CLAUDEX_VERSION"
    release_base="https://github.com/$CLAUDEX_REPOSITORY/releases/download/$release_tag"
    archive_name="claudex-$release_tag.tar.gz"
    archive="$tmp_dir/$archive_name"
    sums="$tmp_dir/SHA256SUMS"

    info "downloading Claudex $CLAUDEX_VERSION"
    download_file "$release_base/$archive_name" "$archive" || die "failed to download Claudex release bundle"
    download_file "$release_base/SHA256SUMS" "$sums" || die "failed to download release checksums"
    release_checksum_matches "$sums" "$archive" || die "Claudex release checksum mismatch"

    mkdir -p "$tmp_dir/bundle"
    tar -xzf "$archive" -C "$tmp_dir/bundle" || die "failed to extract Claudex release bundle"
    bundle_root="$tmp_dir/bundle"
  fi

  install_bundle "$bundle_root"
  ensure_path

  if [ "$INSTALL_ONLY" = 1 ]; then
    info "installed Claudex $CLAUDEX_VERSION"
    return 0
  fi

  info "starting private CLIProxyAPI and Codex OAuth setup"
  if ! "$BIN_DIR/claudex" setup; then
    warn "Claudex was installed, but setup did not complete"
    warn "fix the reported issue and run: $BIN_DIR/claudex setup"
    return 1
  fi

  info "installation complete"
  printf '\nRun now:\n  %s\n' "$BIN_DIR/claudex"
  case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *) printf 'Open a new terminal before using the short command: claudex\n' ;;
  esac
}

if [ "${CLAUDEX_TEST_MODE:-}" = source ]; then
  return 0 2>/dev/null
fi

main "$@"
