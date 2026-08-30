package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"time"

	"github.com/liuzhao1225/claudex/compaction/internal/core"
)

type hookInput struct {
	SessionID          string `json:"session_id"`
	CustomInstructions string `json:"custom_instructions"`
	CompactSummary     string `json:"compact_summary"`
}

func main() {
	if len(os.Args) != 2 {
		return
	}
	payload, err := io.ReadAll(io.LimitReader(os.Stdin, 16*1024*1024))
	if err != nil {
		warn("could not read hook input")
		return
	}
	var input hookInput
	if json.Unmarshal(payload, &input) != nil || input.SessionID == "" {
		warn("received invalid hook input")
		return
	}
	store := core.Store{Root: os.Getenv("CLAUDEX_COMPACTION_STATE_DIR")}
	if store.Root == "" || store.Ensure() != nil {
		warn("compaction state is unavailable")
		return
	}
	switch os.Args[1] {
	case "pre":
		runPre(store, input)
	case "post":
		runPost(store, input)
	}
}

func runPre(store core.Store, input hookInput) {
	_ = store.Prune(time.Now().Add(-30*24*time.Hour), 100)
	_ = store.ClearPending(input.SessionID)
	turn, err := store.LoadTurn(input.SessionID)
	if err != nil {
		warn("no completed Codex turn is available")
		return
	}
	body, err := core.BuildCompactionRequest(turn, input.SessionID, input.CustomInstructions)
	if err != nil {
		warn("could not prepare Codex compaction")
		return
	}
	baseURL := os.Getenv("CLAUDEX_COMPACTION_BASE_URL")
	if baseURL == "" {
		baseURL = os.Getenv("ANTHROPIC_BASE_URL")
	}
	client := core.RemoteClient{
		BaseURL: baseURL,
		Token:   os.Getenv("ANTHROPIC_AUTH_TOKEN"),
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	item, err := client.Compact(ctx, body)
	if err != nil {
		warn("Codex compaction failed; Claude text compaction will continue (" + err.Error() + ")")
		return
	}
	pending := core.Pending{SessionID: input.SessionID, Compaction: item, CreatedAt: time.Now().UTC()}
	if store.SavePending(pending) != nil {
		warn("could not save Codex compaction")
	}
}

func runPost(store core.Store, input hookInput) {
	if input.CompactSummary == "" {
		warn("Claude compact summary was empty")
		return
	}
	if err := store.Promote(input.SessionID, input.CompactSummary); err != nil {
		warn("no Codex compaction was available; Claude text compaction remains active")
		return
	}
	_ = store.Prune(time.Now().Add(-30*24*time.Hour), 100)
}

func warn(message string) {
	_, _ = fmt.Fprintf(os.Stderr, "claudex: warning: %s\n", message)
}
