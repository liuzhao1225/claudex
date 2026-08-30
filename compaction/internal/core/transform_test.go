package core

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestBuildCompactionRequestPreservesControlsAndMovesDeveloperMessage(t *testing.T) {
	turn := Turn{
		Request: json.RawMessage(`{"model":"gpt-test","_claudex_request_id":"private","instructions":"base","input":[{"type":"message","role":"developer","content":[{"type":"input_text","text":"system"}]},{"type":"message","role":"user","content":[{"type":"input_text","text":"hello"}]}],"tools":[{"type":"function","name":"lookup"}],"reasoning":{"effort":"high"}}`),
		Output:  []json.RawMessage{json.RawMessage(`{"type":"message","role":"assistant","content":[{"type":"output_text","text":"answer"}]}`)},
	}
	body, err := BuildCompactionRequest(turn, "session-1", "keep marker")
	if err != nil {
		t.Fatal(err)
	}
	var got map[string]any
	if err := json.Unmarshal(body, &got); err != nil {
		t.Fatal(err)
	}
	input := got["input"].([]any)
	if len(input) != 3 {
		t.Fatalf("input length = %d, want 3", len(input))
	}
	if input[0].(map[string]any)["role"] != "user" || input[2].(map[string]any)["type"] != "compaction_trigger" {
		t.Fatalf("unexpected compact input: %#v", input)
	}
	instructions := got["instructions"].(string)
	for _, wanted := range []string{"base", "system", "keep marker"} {
		if !strings.Contains(instructions, wanted) {
			t.Fatalf("instructions missing %q", wanted)
		}
	}
	if got["prompt_cache_key"] != "session-1" || got["store"] != false || got["stream"] != true {
		t.Fatalf("request controls not preserved: %#v", got)
	}
	if _, exists := got["_claudex_request_id"]; exists {
		t.Fatal("private correlation field reached remote compaction request")
	}
}

func TestBuildCompactionRequestDropsOrphanedFunctionCallFromInterruptedTurn(t *testing.T) {
	turn := Turn{
		Request: json.RawMessage(`{"model":"gpt-test","input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"hello"}]},{"type":"function_call","call_id":"call-complete","name":"lookup","arguments":"{}"},{"type":"function_call_output","call_id":"call-complete","output":"done"}]}`),
		Output: []json.RawMessage{
			json.RawMessage(`{"type":"reasoning","encrypted_content":"opaque"}`),
			json.RawMessage(`{"type":"function_call","call_id":"call-interrupted","name":"lookup","arguments":"{}"}`),
		},
	}

	body, err := BuildCompactionRequest(turn, "session-1", "")
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(body), "call-interrupted") {
		t.Fatalf("orphaned function call survived: %s", body)
	}
	for _, wanted := range []string{"call-complete", "compaction_trigger", "encrypted_content"} {
		if !strings.Contains(string(body), wanted) {
			t.Fatalf("request lost %q: %s", wanted, body)
		}
	}
}

func TestApplyArtifactReplacesSummaryPrefixAndPreservesCurrentSystemAndSuffix(t *testing.T) {
	body := []byte(`{"model":"gpt-test","input":[{"type":"message","role":"developer","content":[{"type":"input_text","text":"current system"}]},{"type":"message","role":"user","content":[{"type":"input_text","text":"This session is being continued from a previous conversation that ran out of context. SUMMARY-123"}]},{"type":"message","role":"user","content":[{"type":"input_text","text":"after compact"}]}]}`)
	artifact := Artifact{Summary: "SUMMARY-123", Compaction: json.RawMessage(`{"type":"compaction","encrypted_content":"opaque"}`)}
	got, changed := ApplyArtifact(body, []Artifact{artifact})
	if !changed {
		t.Fatal("expected artifact replacement")
	}
	var request map[string]any
	_ = json.Unmarshal(got, &request)
	input := request["input"].([]any)
	if len(input) != 3 {
		t.Fatalf("input length = %d, want 3", len(input))
	}
	if input[0].(map[string]any)["role"] != "developer" || input[1].(map[string]any)["type"] != "compaction" {
		t.Fatalf("unexpected replacement: %#v", input)
	}
	if !strings.Contains(textFrom(input[2]), "after compact") {
		t.Fatalf("suffix was not preserved: %#v", input[2])
	}
}

func TestApplyArtifactIgnoresSummaryPastedAfterANormalMessage(t *testing.T) {
	body := []byte(`{"input":[{"role":"user","content":"normal first message"},{"role":"user","content":"This session is being continued from a previous conversation. known summary"}]}`)
	artifact := Artifact{Summary: "known summary", Compaction: json.RawMessage(`{"type":"compaction","encrypted_content":"opaque"}`)}
	got, changed := ApplyArtifact(body, []Artifact{artifact})
	if changed || string(got) != string(body) {
		t.Fatal("a later pasted summary must not replace conversation history")
	}
}

func TestApplyArtifactChoosesTheLongestMatchingSummary(t *testing.T) {
	body := []byte(`{"input":[{"role":"user","content":"This session is being continued from a previous conversation. full summary"}]}`)
	artifacts := []Artifact{
		{Summary: "summary", Compaction: json.RawMessage(`{"type":"compaction","encrypted_content":"short"}`)},
		{Summary: "full summary", Compaction: json.RawMessage(`{"type":"compaction","encrypted_content":"long"}`)},
	}
	got, changed := ApplyArtifact(body, artifacts)
	if !changed || !strings.Contains(string(got), `"encrypted_content":"long"`) {
		t.Fatalf("longest artifact was not selected: %s", got)
	}
}

func TestApplyArtifactFallsBackForMalformedOrInvalidArtifact(t *testing.T) {
	body := []byte(`{"input":[{"role":"user","content":"summary"}]}`)
	got, changed := ApplyArtifact(body, []Artifact{{Summary: "summary", Compaction: json.RawMessage(`{"type":"compaction"}`)}})
	if changed || string(got) != string(body) {
		t.Fatal("invalid artifact must leave request untouched")
	}
}

func TestOutputEventsCollectsReplayableItems(t *testing.T) {
	chunk := []byte("data: {\"type\":\"response.output_item.done\",\"item\":{\"id\":\"x\",\"status\":\"completed\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"ok\"}]}}\n\ndata: {\"type\":\"response.output_item.done\",\"item\":{\"id\":\"search-1\",\"status\":\"completed\",\"type\":\"web_search_call\",\"action\":{\"type\":\"search\",\"query\":\"example\"}}}\n\ndata: {\"type\":\"response.completed\"}\n\n")
	items, completed := OutputEvents(chunk)
	if !completed || len(items) != 2 {
		t.Fatalf("items=%d completed=%v", len(items), completed)
	}
	for _, item := range items {
		if strings.Contains(string(item), `"id"`) || strings.Contains(string(item), `"status"`) {
			t.Fatalf("transient response fields survived: %s", item)
		}
	}
	if !strings.Contains(string(items[1]), `"type":"web_search_call"`) {
		t.Fatalf("built-in tool output was dropped: %s", items[1])
	}
}

func TestSSEDecoderBuffersAnEventSplitAcrossChunks(t *testing.T) {
	decoder := SSEDecoder{}
	first := []byte("data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"hel")
	second := []byte("lo\"}]}}\n\ndata: {\"type\":\"response.completed\"}\n\n")

	firstItems, firstCompleted := decoder.Feed(first)
	secondItems, secondCompleted := decoder.Feed(second)

	if len(firstItems) != 0 || firstCompleted {
		t.Fatalf("incomplete event was emitted: items=%d completed=%v", len(firstItems), firstCompleted)
	}
	if len(secondItems) != 1 || !secondCompleted || !strings.Contains(string(secondItems[0]), `"text":"hello"`) {
		t.Fatalf("split event was lost: items=%s completed=%v", secondItems, secondCompleted)
	}
}
