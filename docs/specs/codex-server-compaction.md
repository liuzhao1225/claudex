# Codex Server Compaction

## Objective

Use Codex remote compaction when Claude Code compacts a Claudex session. Keep Claude Code's built-in text compaction as a safe fallback and do not change the user's global Claude Code settings.

## User-visible behavior

- Claudex loads a bundled Claude Code plugin only for Claudex sessions.
- `PreCompact` asks the local CLIProxyAPI instance to compact the complete translated Codex history.
- `PostCompact` associates the returned opaque item with Claude Code's generated summary.
- Later requests replace that summary and its covered history with the opaque Codex compaction item.
- Resume and fork work because replacement is matched by summary content, not only session ID.
- Any plugin, hook, network, or parsing failure leaves Claude Code's normal text summary untouched.

## Architecture

### CLIProxyAPI plugin

A trusted C ABI plugin has four jobs:

1. Read `X-Claude-Code-Session-Id` in `request.intercept_before` and associate the raw Claude request with its session.
2. Read the translated OpenAI Responses request in `response.normalize_before`.
3. Collect `response.output_item.done` items from the raw Codex stream and atomically persist the completed request plus response output for that session.
4. In `request.normalize`, find a persisted Claude compact summary and replace the covered conversation prefix with its opaque `{type: "compaction"}` item. Preserve current leading developer messages and all items after the summary.

The plugin must pass every request and response through unchanged. Its failures must not reject model traffic.

### Claude Code plugin

Claudex launches Claude Code with a bundled `--plugin-dir`; it does not edit global or project settings.

- `PreCompact` invokes `claudex-compact pre` with hook JSON on stdin.
- `PostCompact` invokes `claudex-compact post` with hook JSON on stdin.

The helper uses the existing local proxy URL and token from environment variables. Hook commands always exit successfully so Claude Code can finish its own compaction.

### Remote compaction request

Build a streaming OpenAI Responses request from the persisted translated request and final response items:

- move leading developer message text into `instructions`;
- preserve model, tools, reasoning, text, and parallel tool settings;
- append `{type: "compaction_trigger"}` to input;
- set `store: false`, `tool_choice: "auto"`, and include reasoning encrypted content;
- include the hook's custom compact instruction in `instructions` when present.

Accept only a completed output item with type `compaction` and non-empty `encrypted_content`.

## State and safety

- State root: `$CLAUDEX_STATE_DIR/compaction`.
- Directories use mode `0700`; files use mode `0600`.
- Session and summary filenames are SHA-256 hashes, never raw IDs or summaries.
- Writes are temporary-file plus rename.
- Remove stale pending files before each `PreCompact` attempt.
- Prune bounded stale artifacts.
- Never log auth tokens, opaque payloads, full prompts, or summaries.

## Packaging

Bundle native artifacts for:

- Darwin arm64
- Darwin amd64
- Linux arm64
- Linux amd64

The installer selects the current target and installs the helper and CLIProxyAPI plugin into Claudex-owned data directories. Proxy configuration enables only the bundled plugin and points it at the private compaction state directory.

## Acceptance metrics

1. Unit tests cover translated-history capture, SSE item collection, summary replacement, malformed input fallback, permissions, and atomic persistence.
2. Existing Bats tests remain green on macOS and Linux.
3. A real Claudex session preserves 5 of 5 unique probe facts after `/compact`.
4. The first post-compact upstream request contains one opaque compaction item and omits the covered text-summary history.
5. Resume and fork each preserve 5 of 5 probe facts.
6. With remote compaction forced to fail, Claude Code's text-summary flow still completes and recalls 5 of 5 probe facts.
7. The post-compact explicit input item count is lower than the pre-compact item count.
