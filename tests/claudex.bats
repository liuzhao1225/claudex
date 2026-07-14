#!/usr/bin/env bats

setup() {
  REPO_ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  TEST_HOME=$(mktemp -d "${TMPDIR:-/tmp}/claudex-test.XXXXXX")
  export HOME="$TEST_HOME"
  export CLAUDEX_CONFIG_DIR="$TEST_HOME/config/claudex"
  export CLAUDEX_DATA_DIR="$TEST_HOME/data/claudex"
  export CLAUDEX_STATE_DIR="$TEST_HOME/state/claudex"
  export CLAUDEX_BIN_DIR="$TEST_HOME/bin"
  export CLAUDEX_TEST_MODE=source
  # shellcheck disable=SC1091
  source "$REPO_ROOT/bin/claudex"
  unset CLAUDEX_TEST_MODE
}

teardown() {
  rm -rf "$TEST_HOME"
}

@test "maps every supported OS and architecture" {
  run target_for Darwin arm64
  [ "$status" -eq 0 ]
  [ "$output" = darwin_aarch64 ]

  run target_for Darwin x86_64
  [ "$status" -eq 0 ]
  [ "$output" = darwin_amd64 ]

  run target_for Linux aarch64
  [ "$status" -eq 0 ]
  [ "$output" = linux_aarch64 ]

  run target_for Linux amd64
  [ "$status" -eq 0 ]
  [ "$output" = linux_amd64 ]

  run target_for FreeBSD amd64
  [ "$status" -ne 0 ]
}

@test "selects the next free port without killing the listener" {
  port_is_listening() {
    [ "$1" -eq 8317 ]
  }

  run find_free_port 8317
  [ "$status" -eq 0 ]
  [ "$output" = 8318 ]
}

@test "writes a localhost-only private CPA configuration" {
  ensure_dirs
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=0123456789abcdef
  save_settings
  write_proxy_config

  [ "$(file_mode "$SETTINGS_FILE")" = 600 ]
  [ "$(file_mode "$CPA_CONFIG")" = 600 ]
  [ "$(file_mode "$HEADER_FILE")" = 600 ]
  grep -Fq 'host: "127.0.0.1"' "$CPA_CONFIG"
  grep -Fq 'allow-remote: false' "$CPA_CONFIG"
  grep -Fq 'secret-key: ""' "$CPA_CONFIG"
  grep -Fq 'disable-control-panel: true' "$CPA_CONFIG"
  grep -Fq 'commercial-mode: true' "$CPA_CONFIG"
  grep -Fq "auth-dir: '$AUTH_DIR'" "$CPA_CONFIG"
}

@test "recognizes an exact model and lists GPT models" {
  response='{"data":[{"id":"gpt-5.6-sol"},{"id":"gpt-5.4"},{"id":"claude-x"}]}'

  run model_in_response "$response" gpt-5.6-sol
  [ "$status" -eq 0 ]

  run model_in_response "$response" gpt-5.6
  [ "$status" -ne 0 ]

  run list_gpt_models "$response"
  [ "$status" -eq 0 ]
  [[ "$output" == *gpt-5.6-sol* ]]
}

@test "does not trust a stale or unrelated PID" {
  ensure_dirs
  CPA_BIN="$TEST_HOME/private/cli-proxy-api"
  printf '%s\n' "$$" >"$PID_FILE"

  run owned_pid
  [ "$status" -ne 0 ]
}

@test "recognizes only the exact private executable for an owned PID" {
  ensure_dirs
  mkdir -p "$TEST_HOME/private"
  cp /bin/sleep "$TEST_HOME/private/cli-proxy-api"
  chmod +x "$TEST_HOME/private/cli-proxy-api"
  CPA_BIN="$TEST_HOME/private/cli-proxy-api"
  "$CPA_BIN" 30 &
  private_pid=$!

  run process_matches_proxy "$private_pid"
  kill "$private_pid" 2>/dev/null || true
  wait "$private_pid" 2>/dev/null || true

  [ "$status" -eq 0 ]
}

@test "injects documented gateway variables and the default model once" {
  mkdir -p "$TEST_HOME/fake-bin"
  cat >"$TEST_HOME/fake-bin/claude" <<'SCRIPT'
#!/usr/bin/env bash
printf 'base=%s\n' "$ANTHROPIC_BASE_URL"
printf 'token=%s\n' "$ANTHROPIC_AUTH_TOKEN"
printf 'model=%s\n' "$ANTHROPIC_MODEL"
printf 'subagent=%s\n' "$CLAUDE_CODE_SUBAGENT_MODEL"
printf 'args='
printf '<%s>' "$@"
printf '\n'
SCRIPT
  chmod +x "$TEST_HOME/fake-bin/claude"
  export PATH="$TEST_HOME/fake-bin:$PATH"

  ensure_dirs
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=test-token
  save_settings
  write_proxy_config
  start_proxy() { return 0; }
  models_response() { printf '%s\n' '{"data":[{"id":"gpt-5.6-sol"},{"id":"gpt-alt"}]}'; }

  run launch_claude --continue
  [ "$status" -eq 0 ]
  [[ "$output" == *"base=http://127.0.0.1:8317"* ]]
  [[ "$output" == *"model=gpt-5.6-sol"* ]]
  [[ "$output" == *"subagent=gpt-5.6-sol"* ]]
  [[ "$output" == *"args=<--model><gpt-5.6-sol><--continue>"* ]]
}

@test "preserves an explicit Claude model without adding a duplicate" {
  mkdir -p "$TEST_HOME/fake-bin"
  cat >"$TEST_HOME/fake-bin/claude" <<'SCRIPT'
#!/usr/bin/env bash
printf 'model=%s\n' "$ANTHROPIC_MODEL"
printf 'args='
printf '<%s>' "$@"
printf '\n'
SCRIPT
  chmod +x "$TEST_HOME/fake-bin/claude"
  export PATH="$TEST_HOME/fake-bin:$PATH"

  ensure_dirs
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=test-token
  save_settings
  write_proxy_config
  start_proxy() { return 0; }
  models_response() { printf '%s\n' '{"data":[{"id":"gpt-5.6-sol"},{"id":"gpt-alt"}]}'; }

  run launch_claude --model gpt-alt --print hello
  [ "$status" -eq 0 ]
  [[ "$output" == *"model=gpt-alt"* ]]
  [[ "$output" == *"args=<--model><gpt-alt><--print><hello>"* ]]
}

@test "doctor never prints the local token" {
  ensure_dirs
  mkdir -p "$TEST_HOME/fake-bin" "$DATA_DIR/cliproxyapi/current" "$DATA_DIR/deps"
  cat >"$TEST_HOME/fake-bin/claude" <<'SCRIPT'
#!/usr/bin/env bash
printf '2.1.162\n'
SCRIPT
  cat >"$TEST_HOME/fake-bin/codex" <<'SCRIPT'
#!/usr/bin/env bash
printf 'codex-cli 0.136.0\n'
SCRIPT
  chmod +x "$TEST_HOME/fake-bin/claude" "$TEST_HOME/fake-bin/codex"
  export PATH="$TEST_HOME/fake-bin:$PATH"

  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=super-secret-local-token
  save_settings
  write_proxy_config
  cp "$REPO_ROOT/deps/cliproxyapi.lock" "$LOCK_FILE"
  : >"$CPA_BIN"
  chmod +x "$CPA_BIN"
  checksum_file "$CPA_BIN" >"$(dirname "$CPA_BIN")/.binary-sha256"
  health_ok() { return 0; }
  models_response() { printf '%s\n' '{"data":[{"id":"gpt-5.6-sol"}]}'; }

  run doctor_command
  [ "$status" -eq 0 ]
  [[ "$output" != *super-secret-local-token* ]]
}

@test "no-browser login passes the documented OAuth flags" {
  ensure_dirs
  mkdir -p "$(dirname "$CPA_BIN")"
  cat >"$CPA_BIN" <<SCRIPT
#!/usr/bin/env bash
printf '%s\n' "\$@" >"$TEST_HOME/oauth-args"
SCRIPT
  chmod +x "$CPA_BIN"
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=test-token
  save_settings
  write_proxy_config
  stop_proxy() { return 0; }
  port_is_listening() { return 1; }

  run run_login true
  [ "$status" -eq 0 ]
  grep -Fxq -- -codex-login "$TEST_HOME/oauth-args"
  grep -Fxq -- -no-browser "$TEST_HOME/oauth-args"
  grep -Fxq -- -oauth-callback-port "$TEST_HOME/oauth-args"
  grep -Fxq -- 1455 "$TEST_HOME/oauth-args"
}

@test "startup timeout terminates the new proxy and removes its PID file" {
  ensure_dirs
  mkdir -p "$(dirname "$CPA_BIN")"
  cat >"$CPA_BIN" <<SCRIPT
#!/usr/bin/env bash
printf '%s\n' "\$\$" >"$TEST_HOME/fake-proxy.pid"
while :; do /bin/sleep 1; done
SCRIPT
  chmod +x "$CPA_BIN"
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=test-token
  save_settings
  write_proxy_config
  health_ok() { return 1; }
  port_is_listening() { return 1; }
  process_matches_proxy() {
    while [ ! -f "$TEST_HOME/fake-proxy.pid" ]; do
      /bin/sleep 0.01
    done
    kill -0 "$1" >/dev/null 2>&1
  }
  sleep() { return 0; }

  run start_proxy
  [ "$status" -ne 0 ]
  [[ "$output" == *"did not become healthy"* ]]
  [ ! -e "$PID_FILE" ]
  fake_pid=$(cat "$TEST_HOME/fake-proxy.pid")
  ! kill -0 "$fake_pid" >/dev/null 2>&1
}

@test "setup reports GPT alternatives and never substitutes a missing model" {
  require_claude() { return 0; }
  port_is_listening() { return 1; }
  download_cpa() { return 0; }
  run_login() { return 0; }
  start_proxy() { return 0; }
  models_response() {
    printf '%s\n' '{"data":[{"id":"gpt-5.4"},{"id":"gpt-5.5"}]}'
  }

  run setup_command --model gpt-5.6-sol
  [ "$status" -ne 0 ]
  [[ "$output" == *"model 'gpt-5.6-sol' is not available"* ]]
  [[ "$output" == *"gpt-5.4"* ]]
  [[ "$output" == *"gpt-5.5"* ]]
}

@test "operation lock rejects a concurrent live owner" {
  ensure_dirs
  mkdir "$LOCK_DIR"
  printf '%s\n' another-operation >"$LOCK_DIR/token"
  printf '%s\n' "$$" >"$LOCK_DIR/pid"
  unset CLAUDEX_LOCK_TOKEN
  LOCK_HELD=false
  sleep() { return 0; }

  run acquire_lock
  [ "$status" -ne 0 ]
  [[ "$output" == *"another Claudex operation is in progress"* ]]
}

@test "failed post-update health check restores the installed CLI and lock" {
  ensure_dirs
  mkdir -p "$BIN_DIR"
  cp "$REPO_ROOT/bin/claudex" "$BIN_DIR/claudex"
  chmod +x "$BIN_DIR/claudex"
  cp "$REPO_ROOT/deps/cliproxyapi.lock" "$LOCK_FILE"
  printf '%s\n' 0.1.0 >"$DATA_DIR/VERSION"
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=test-token
  save_settings
  write_proxy_config

  release_fixture="$TEST_HOME/release"
  mkdir -p "$release_fixture"
  printf '%s\n' 0.1.1 >"$release_fixture/VERSION"
  cat >"$release_fixture/install.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -e
cat >"$CLAUDEX_BIN_DIR/claudex" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = setup ]; then
  exit 1
fi
if [ "${1:-}" = rollback ]; then
  exec "$CLAUDEX_TEST_ORIGINAL" "$@"
fi
exit 0
STUB
chmod 755 "$CLAUDEX_BIN_DIR/claudex"
printf '%s\n' changed-lock >"$CLAUDEX_DATA_DIR/deps/cliproxyapi.lock"
SCRIPT
  chmod +x "$release_fixture/install.sh"
  {
    printf '%s  install.sh\n' "$(checksum_file "$release_fixture/install.sh")"
    printf '%s  VERSION\n' "$(checksum_file "$release_fixture/VERSION")"
  } >"$release_fixture/SHA256SUMS"

  export CLAUDEX_TEST_ORIGINAL="$REPO_ROOT/bin/claudex"
  download_file() {
    cp "$release_fixture/$(basename "$2")" "$2"
  }
  health_ok() { return 1; }

  run run_locked update_command
  [ "$status" -ne 0 ]
  [[ "$output" == *"rolling back"* ]]
  cmp -s "$BIN_DIR/claudex" "$REPO_ROOT/bin/claudex"
  cmp -s "$LOCK_FILE" "$REPO_ROOT/deps/cliproxyapi.lock"
  [ "$(tr -d '[:space:]' <"$DATA_DIR/VERSION")" = 0.1.0 ]
}
