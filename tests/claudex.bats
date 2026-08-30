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

@test "waits for a model while CPA finishes loading its catalog" {
  catalog_count="$TEST_HOME/catalog-count"
  printf '%s\n' 0 >"$catalog_count"
  models_response() {
    count=$(cat "$catalog_count")
    count=$((count + 1))
    printf '%s\n' "$count" >"$catalog_count"
    if [ "$count" -lt 3 ]; then
      printf '%s\n' '{"data":[]}'
    else
      printf '%s\n' '{"data":[{"id":"gpt-5.6-sol"}]}'
    fi
  }
  sleep() { return 0; }

  run wait_for_model gpt-5.6-sol 5
  [ "$status" -eq 0 ]
  [[ "$output" == *'"id":"gpt-5.6-sol"'* ]]
  [ "$(cat "$catalog_count")" -eq 3 ]
}

@test "recovers when the model catalog is temporarily unreachable" {
  catalog_count="$TEST_HOME/catalog-count"
  printf '%s\n' 0 >"$catalog_count"
  models_response() {
    count=$(cat "$catalog_count")
    count=$((count + 1))
    printf '%s\n' "$count" >"$catalog_count"
    [ "$count" -gt 1 ] || return 1
    printf '%s\n' '{"data":[{"id":"gpt-5.6-sol"}]}'
  }
  sleep() { return 0; }

  run wait_for_model gpt-5.6-sol 3
  [ "$status" -eq 0 ]
  [ "$(cat "$catalog_count")" -eq 2 ]
}

@test "keeps the last valid catalog when a later query fails" {
  catalog_count="$TEST_HOME/catalog-count"
  printf '%s\n' 0 >"$catalog_count"
  models_response() {
    count=$(cat "$catalog_count")
    count=$((count + 1))
    printf '%s\n' "$count" >"$catalog_count"
    [ "$count" -lt 2 ] || return 1
    printf '%s\n' '{"data":[{"id":"gpt-5.5"}]}'
  }
  sleep() { return 0; }

  run wait_for_model gpt-5.6-sol 3
  [ "$status" -eq 1 ]
  [[ "$output" == *'"id":"gpt-5.5"'* ]]
}

@test "distinguishes an unreachable catalog from a missing model" {
  models_response() { return 1; }
  sleep() { return 0; }

  run wait_for_model gpt-5.6-sol 2
  [ "$status" -eq 2 ]
  [[ "$output" == *"catalog checks"* ]]
  [[ "$output" != *'"data"'* ]]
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

@test "migrates a healthy v0.1.0 PID identity written in another locale" {
  ensure_dirs
  mkdir -p "$TEST_HOME/private"
  cp /bin/sleep "$TEST_HOME/private/cli-proxy-api"
  chmod +x "$TEST_HOME/private/cli-proxy-api"
  CPA_BIN="$TEST_HOME/private/cli-proxy-api"
  "$CPA_BIN" 30 &
  private_pid=$!
  runtime_cpa=$(resolved_executable_path "$CPA_BIN")
  {
    printf '%s\n' "$private_pid"
    printf '%s\n' "$runtime_cpa"
    printf '%s\n' '二  7月/14 19:20:58 2026'
  } >"$PID_FILE"
  chmod 600 "$PID_FILE"
  health_ok() { return 0; }

  run owned_pid
  canonical_start=$(process_start_identity "$private_pid")
  health_ok() { return 1; }
  run owned_pid
  kill "$private_pid" 2>/dev/null || true
  wait "$private_pid" 2>/dev/null || true

  [ "$status" -eq 0 ]
  [ "$output" = "$private_pid" ]
  [ "$(sed -n '3p' "$PID_FILE")" = "$canonical_start" ]
  [ "$(file_mode "$PID_FILE")" = 600 ]
}

@test "rejects legacy PID migration when the executable path does not match" {
  ensure_dirs
  mkdir -p "$TEST_HOME/private"
  cp /bin/sleep "$TEST_HOME/private/cli-proxy-api"
  chmod +x "$TEST_HOME/private/cli-proxy-api"
  CPA_BIN="$TEST_HOME/private/cli-proxy-api"
  /bin/sleep 30 &
  unrelated_pid=$!
  runtime_cpa=$(resolved_executable_path "$CPA_BIN")
  write_pid_file "$unrelated_pid" "$runtime_cpa" 'legacy-localized-start'
  health_ok() { return 0; }

  run owned_pid
  kill "$unrelated_pid" 2>/dev/null || true
  wait "$unrelated_pid" 2>/dev/null || true

  [ "$status" -eq 1 ]
  [ "$(sed -n '3p' "$PID_FILE")" = legacy-localized-start ]
}

@test "preserves an unhealthy legacy private process for safe recovery" {
  ensure_dirs
  mkdir -p "$TEST_HOME/private"
  cp /bin/sleep "$TEST_HOME/private/cli-proxy-api"
  chmod +x "$TEST_HOME/private/cli-proxy-api"
  CPA_BIN="$TEST_HOME/private/cli-proxy-api"
  "$CPA_BIN" 30 &
  private_pid=$!
  runtime_cpa=$(resolved_executable_path "$CPA_BIN")
  write_pid_file "$private_pid" "$runtime_cpa" 'legacy-localized-start'
  health_ok() { return 1; }

  run stop_proxy

  [ "$status" -ne 0 ]
  kill -0 "$private_pid"
  [ -f "$PID_FILE" ]
  [ "$(sed -n '3p' "$PID_FILE")" = legacy-localized-start ]
  [[ "$output" == *"was not stopped"* ]]

  kill "$private_pid" 2>/dev/null || true
  wait "$private_pid" 2>/dev/null || true
}

@test "status reports an unverified live legacy process instead of stopped" {
  PORT=8317
  MODEL=gpt-5.6-sol
  load_settings() { return 0; }
  health_ok() { return 1; }
  owned_pid() { return 2; }

  run status_command
  [ "$status" -ne 0 ]
  [[ "$output" == *"live private process"* ]]
  [[ "$output" != *"stopped"* ]]
}

@test "preserves a legacy PID when canonical identity cannot be read" {
  ensure_dirs
  mkdir -p "$TEST_HOME/private"
  cp /bin/sleep "$TEST_HOME/private/cli-proxy-api"
  chmod +x "$TEST_HOME/private/cli-proxy-api"
  CPA_BIN="$TEST_HOME/private/cli-proxy-api"
  "$CPA_BIN" 30 &
  private_pid=$!
  runtime_cpa=$(resolved_executable_path "$CPA_BIN")
  write_pid_file "$private_pid" "$runtime_cpa" 'legacy-localized-start'
  health_ok() { return 0; }
  original_process_start_identity=$(process_start_identity "$private_pid")
  process_start_identity() {
    [ "$1" != "$private_pid" ] || return 1
    printf '%s\n' "$original_process_start_identity"
  }

  run owned_pid
  kill "$private_pid" 2>/dev/null || true
  wait "$private_pid" 2>/dev/null || true

  [ "$status" -eq 2 ]
  [ "$(sed -n '3p' "$PID_FILE")" = legacy-localized-start ]
}

@test "preserves a legacy PID when its canonical rewrite fails" {
  ensure_dirs
  mkdir -p "$TEST_HOME/private"
  cp /bin/sleep "$TEST_HOME/private/cli-proxy-api"
  chmod +x "$TEST_HOME/private/cli-proxy-api"
  CPA_BIN="$TEST_HOME/private/cli-proxy-api"
  "$CPA_BIN" 30 &
  private_pid=$!
  runtime_cpa=$(resolved_executable_path "$CPA_BIN")
  write_pid_file "$private_pid" "$runtime_cpa" 'legacy-localized-start'
  health_ok() { return 0; }
  write_pid_file() { return 1; }

  run owned_pid
  kill "$private_pid" 2>/dev/null || true
  wait "$private_pid" 2>/dev/null || true

  [ "$status" -eq 2 ]
  [ "$(sed -n '3p' "$PID_FILE")" = legacy-localized-start ]
}

@test "cleans a temporary PID file when its atomic move fails" {
  ensure_dirs
  mv() { return 1; }

  run write_pid_file 123 /private/cli-proxy-api canonical-start

  [ "$status" -ne 0 ]
  [ ! -e "$PID_FILE" ]
  [ ! -e "$PID_FILE.tmp.$$" ]
}

@test "terminates a new proxy when its PID file cannot be recorded" {
  ensure_dirs
  mkdir -p "$TEST_HOME/private"
  cp /bin/sleep "$TEST_HOME/private/cli-proxy-api"
  chmod +x "$TEST_HOME/private/cli-proxy-api"
  CPA_BIN="$TEST_HOME/private/cli-proxy-api"
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=test-token
  save_settings
  write_proxy_config
  health_ok() { return 1; }
  port_is_listening() { return 1; }
  nohup() { exec /bin/sleep 30; }
  process_start_identity() { printf '%s\n' canonical-start; }
  process_matches_proxy() { return 0; }
  started_pid_file="$TEST_HOME/started-pid"
  write_pid_file() {
    printf '%s\n' "$1" >"$started_pid_file"
    return 1
  }

  run start_proxy
  started_pid=$(cat "$started_pid_file")
  alive=false
  process_state=$(ps -p "$started_pid" -o stat= 2>/dev/null | sed 's/^[[:space:]]*//' || true)
  case "$process_state" in
    '' | Z*) ;;
    *)
    alive=true
    kill -KILL "$started_pid" 2>/dev/null || true
      ;;
  esac

  [ "$status" -ne 0 ]
  [ "$alive" = false ]
  [[ "$output" == *"new process was terminated"* ]]
}

@test "waits while a cold-started child retains its start identity before exec" {
  ensure_dirs
  mkdir -p "$(dirname "$CPA_BIN")"
  cp /bin/sleep "$CPA_BIN"
  chmod +x "$CPA_BIN"
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=test-token
  save_settings
  write_proxy_config
  health_count="$TEST_HOME/health-count"
  printf '%s\n' 0 >"$health_count"
  health_ok() {
    count=$(cat "$health_count")
    count=$((count + 1))
    printf '%s\n' "$count" >"$health_count"
    [ "$count" -ge 3 ]
  }
  port_is_listening() { return 1; }
  nohup() { exec /bin/sleep 30; }
  process_start_identity() { printf '%s\n' canonical-start; }
  process_matches_proxy() { return 1; }
  process_has_start_identity() { return 0; }
  sleep() { return 0; }

  run start_proxy
  started_pid=$(sed -n '1p' "$PID_FILE")
  kill "$started_pid" 2>/dev/null || true
  wait "$started_pid" 2>/dev/null || true

  [ "$status" -eq 0 ]
  [ "$(cat "$health_count")" -eq 3 ]
  [[ "$output" != *"proxy exited during startup"* ]]
}

@test "prefers the native Claude binary installed beside Claudex" {
  mkdir -p "$BIN_DIR" "$TEST_HOME/fallback-bin"
  : >"$BIN_DIR/claude"
  : >"$TEST_HOME/fallback-bin/claude"
  chmod +x "$BIN_DIR/claude" "$TEST_HOME/fallback-bin/claude"
  export PATH="$TEST_HOME/fallback-bin:$PATH"

  run find_claude

  [ "$status" -eq 0 ]
  [ "$output" = "$BIN_DIR/claude" ]
}

@test "launch fails fast when Codex OAuth credentials are missing" {
  mkdir -p "$TEST_HOME/fake-bin"
  cat >"$TEST_HOME/fake-bin/claude" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
  chmod +x "$TEST_HOME/fake-bin/claude"
  export PATH="$TEST_HOME/fake-bin:$PATH"
  ensure_dirs
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=test-token
  save_settings
  start_proxy() { return 0; }

  run launch_claude

  [ "$status" -ne 0 ]
  [[ "$output" == *"Codex OAuth credentials are missing"* ]]
  [[ "$output" == *"claudex login --no-browser"* ]]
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
  printf '{}\n' >"$AUTH_DIR/codex-test.json"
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
  printf '{}\n' >"$AUTH_DIR/codex-test.json"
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

@test "launch distinguishes an unreachable catalog from a missing model" {
  mkdir -p "$TEST_HOME/fake-bin"
  cat >"$TEST_HOME/fake-bin/claude" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
  chmod +x "$TEST_HOME/fake-bin/claude"
  export PATH="$TEST_HOME/fake-bin:$PATH"

  ensure_dirs
  printf '{}\n' >"$AUTH_DIR/codex-test.json"
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=test-token
  load_settings() { return 0; }
  start_proxy() { return 0; }
  wait_for_model() { return 2; }

  run launch_claude
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not query the model catalog"* ]]
  [[ "$output" != *"is unavailable"* ]]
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
  printf '{}\n' >"$AUTH_DIR/codex-test.json"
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
  sleep() { return 0; }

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
  printf '%s\n' 0.1.1 >"$DATA_DIR/VERSION"
  PORT=8317
  MODEL=gpt-5.6-sol
  LOCAL_TOKEN=test-token
  save_settings
  write_proxy_config

  release_fixture="$TEST_HOME/release"
  mkdir -p "$release_fixture"
  printf '%s\n' 0.1.2 >"$release_fixture/VERSION"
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
  [ "$(tr -d '[:space:]' <"$DATA_DIR/VERSION")" = 0.1.1 ]
}
