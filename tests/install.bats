#!/usr/bin/env bats

setup() {
  REPO_ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  TEST_HOME=$(mktemp -d "${TMPDIR:-/tmp}/claudex-install-test.XXXXXX")
}

teardown() {
  rm -rf "$TEST_HOME"
}

@test "stops before mutation when Claude Code is missing" {
  run env \
    HOME="$TEST_HOME" \
    SHELL=/bin/bash \
    PATH=/usr/bin:/bin \
    CLAUDEX_SOURCE_DIR="$REPO_ROOT" \
    bash "$REPO_ROOT/install.sh"

  [ "$status" -ne 0 ]
  [[ "$output" == *"https://code.claude.com/docs/en/installation"* ]]
  [ ! -e "$TEST_HOME/.local/bin/claudex" ]
}

@test "preflight identifies a missing runtime dependency" {
  run bash -c '
    export HOME="$1"
    export CLAUDEX_TEST_MODE=source
    source "$2/install.sh"
    command_exists() { [ "$1" != tar ]; }
    preflight
  ' _ "$TEST_HOME" "$REPO_ROOT"

  [ "$status" -ne 0 ]
  [[ "$output" == *"tar is required"* ]]
  [ ! -e "$TEST_HOME/.local/share/claudex" ]
}

@test "install-only mode atomically installs private files" {
  run env \
    HOME="$TEST_HOME" \
    SHELL=/bin/bash \
    CLAUDEX_SOURCE_DIR="$REPO_ROOT" \
    CLAUDEX_INSTALL_ONLY=1 \
    bash "$REPO_ROOT/install.sh"

  [ "$status" -eq 0 ]
  [ -x "$TEST_HOME/.local/bin/claudex" ]
  [ -f "$TEST_HOME/.local/share/claudex/deps/cliproxyapi.lock" ]
  [ "$(tr -d '[:space:]' <"$TEST_HOME/.local/share/claudex/VERSION")" = 0.2.0 ]
  [ -x "$TEST_HOME/.local/share/claudex/claude-plugin/claudex-compaction/bin/claudex-compact" ]
  [ -f "$TEST_HOME/.local/share/claudex/claude-plugin/claudex-compaction/hooks/hooks.json" ]
  find "$TEST_HOME/.local/share/claudex/cliproxyapi/plugins" -type f -name 'claudex-compaction.*' | grep -q .
}

@test "PATH modification is idempotent" {
  run env \
    HOME="$TEST_HOME" \
    SHELL=/bin/bash \
    PATH=/usr/bin:/bin \
    CLAUDEX_SOURCE_DIR="$REPO_ROOT" \
    CLAUDEX_INSTALL_ONLY=1 \
    bash "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]

  run env \
    HOME="$TEST_HOME" \
    SHELL=/bin/bash \
    PATH=/usr/bin:/bin \
    CLAUDEX_SOURCE_DIR="$REPO_ROOT" \
    CLAUDEX_INSTALL_ONLY=1 \
    bash "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]

  run grep -c '^# >>> claudex >>>$' "$TEST_HOME/.bash_profile"
  if [ "$(uname -s)" = Darwin ]; then
    [ "$status" -eq 0 ]
    [ "$output" = 1 ]
  else
    run grep -c '^# >>> claudex >>>$' "$TEST_HOME/.bashrc"
    [ "$status" -eq 0 ]
    [ "$output" = 1 ]
  fi
}

@test "checksum verification rejects a changed release file" {
  printf 'payload\n' >"$TEST_HOME/artifact"
  printf '%064d  artifact\n' 0 >"$TEST_HOME/SHA256SUMS"

  run bash -c '
    export HOME="$1"
    export CLAUDEX_TEST_MODE=source
    source "$2/install.sh"
    release_checksum_matches "$1/SHA256SUMS" "$1/artifact"
  ' _ "$TEST_HOME" "$REPO_ROOT"
  [ "$status" -ne 0 ]
}

@test "release package contains only the expected runtime files" {
  output_dir="$TEST_HOME/dist"
  run "$REPO_ROOT/scripts/package.sh" v0.2.0 "$output_dir"
  [ "$status" -eq 0 ]

  run tar -tzf "$output_dir/claudex-v0.2.0.tar.gz"
  [ "$status" -eq 0 ]
  [[ "$output" == *"./bin/claudex"* ]]
  [[ "$output" == *"./deps/cliproxyapi.lock"* ]]
  [[ "$output" == *"./VERSION"* ]]
  [[ "$output" == *"./compaction/artifacts/"* ]]
  [[ "$output" == *"./compaction/claude-plugin/hooks/hooks.json"* ]]
  [ -f "$output_dir/SHA256SUMS" ]
}

@test "rejects a managed data directory that could delete HOME" {
  printf 'keep-me\n' >"$TEST_HOME/sentinel"

  run env \
    HOME="$TEST_HOME" \
    CLAUDEX_DATA_DIR="$TEST_HOME" \
    "$REPO_ROOT/bin/claudex" version

  [ "$status" -ne 0 ]
  [[ "$output" == *"unsafe data directory"* ]]
  [ "$(cat "$TEST_HOME/sentinel")" = keep-me ]
}

@test "installer fails before partial installation when the bin path is invalid" {
  printf 'not-a-directory\n' >"$TEST_HOME/not-a-directory"

  run env \
    HOME="$TEST_HOME" \
    SHELL=/bin/bash \
    CLAUDEX_BIN_DIR="$TEST_HOME/not-a-directory" \
    CLAUDEX_SOURCE_DIR="$REPO_ROOT" \
    CLAUDEX_INSTALL_ONLY=1 \
    bash "$REPO_ROOT/install.sh"

  [ "$status" -ne 0 ]
  [ ! -e "$TEST_HOME/.local/share/claudex" ]
}

@test "uninstall keep-auth preserves verified OAuth files" {
  run env \
    HOME="$TEST_HOME" \
    SHELL=/bin/bash \
    CLAUDEX_SOURCE_DIR="$REPO_ROOT" \
    CLAUDEX_INSTALL_ONLY=1 \
    bash "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]

  auth_dir="$TEST_HOME/.local/share/claudex/auth"
  mkdir -p "$auth_dir"
  printf 'oauth-fixture\n' >"$auth_dir/account.json"
  chmod 600 "$auth_dir/account.json"

  run env HOME="$TEST_HOME" "$TEST_HOME/.local/bin/claudex" uninstall --keep-auth
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_HOME/.local/bin/claudex" ]
  [ "$(cat "$auth_dir/account.json")" = oauth-fixture ]
}

@test "uninstall never truncates an incomplete shell PATH block" {
  run env \
    HOME="$TEST_HOME" \
    SHELL=/bin/bash \
    PATH=/usr/bin:/bin \
    CLAUDEX_SOURCE_DIR="$REPO_ROOT" \
    CLAUDEX_INSTALL_ONLY=1 \
    bash "$REPO_ROOT/install.sh"
  [ "$status" -eq 0 ]

  rc_file=$(cat "$TEST_HOME/.local/share/claudex/shell-rc")
  sed '$d' "$rc_file" >"$rc_file.tmp"
  printf 'user-content-after-incomplete-block\n' >>"$rc_file.tmp"
  mv "$rc_file.tmp" "$rc_file"

  run env HOME="$TEST_HOME" "$TEST_HOME/.local/bin/claudex" uninstall
  [ "$status" -eq 0 ]
  [[ "$output" == *"incomplete Claudex PATH block"* ]]
  grep -Fq 'user-content-after-incomplete-block' "$rc_file"
}
