# Claudex startup reliability

## Objective

Make the first Claudex launch after a cold WSL boot deterministic and give users a direct recovery command when Codex OAuth credentials are absent.

## Target files

- `bin/claudex`
- `tests/claudex.bats`
- `README.md`

## Requirements

1. A newly forked proxy process whose PID and start identity still match must be treated as starting while WSL finishes loading its executable.
2. Startup must remain bounded and terminate the owned child after the existing timeout.
3. Launch must fail before invoking Claude Code when the private OAuth directory has no JSON credentials.
4. Claudex must prefer the native Claude Code binary installed beside Claudex over a host executable inherited through WSL interop.
5. Existing PID ownership, model selection, and launch tests must continue to pass.

## Design

Keep strict executable-path verification for persisted proxy ownership. During the bounded startup loop only, accept the weaker but PID-reuse-safe invariant that the child retains the exact start identity recorded immediately after fork. Once the executable becomes readable, the existing strict check applies. Resolve Claude Code from Claudex's own bin directory first, then fall back to `PATH` for normal macOS and Linux installations.
