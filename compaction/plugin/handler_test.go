package main

import (
	"encoding/base64"
	"encoding/json"
	"path/filepath"
	"testing"

	"github.com/liuzhao1225/claudex/compaction/internal/core"
)

func TestHandlerCapturesCompletedTranslatedTurn(t *testing.T) {
	root := filepath.Join(t.TempDir(), "state")
	h := newPluginHandler()
	h.store = core.Store{Root: root}
	_ = h.store.Ensure()
	rawRequest := []byte(`{"model":"gpt","messages":[]}`)
	intercept := map[string]any{"SourceFormat": "claude", "Headers": map[string][]string{"X-Claude-Code-Session-Id": {"session-1"}}, "Body": rawRequest}
	correlated := h.intercept(mustJSON(t, intercept), true).(map[string]any)["Body"].([]byte)
	translated := []byte(`{"model":"gpt","input":[{"role":"user","content":"hello"}]}`)
	chunk := completedChunk("ok")
	split := len(chunk) / 2
	response := map[string]any{"OriginalRequest": correlated, "TranslatedRequest": translated, "Body": chunk[:split]}
	h.captureResponse(mustJSON(t, response))
	response["Body"] = chunk[split:]
	h.captureResponse(mustJSON(t, response))
	turn, err := h.store.LoadTurn("session-1")
	if err != nil || len(turn.Output) != 1 || string(turn.Request) != string(translated) {
		t.Fatalf("turn=%#v err=%v", turn, err)
	}
}

func TestHandlerSeparatesIdenticalConcurrentRequestBodies(t *testing.T) {
	root := filepath.Join(t.TempDir(), "state")
	h := newPluginHandler()
	h.store = core.Store{Root: root}
	_ = h.store.Ensure()
	rawRequest := []byte(`{"model":"gpt","messages":[]}`)
	correlated := make(map[string][]byte)
	for _, sessionID := range []string{"session-a", "session-b"} {
		request := map[string]any{"SourceFormat": "claude", "Headers": map[string][]string{"X-Claude-Code-Session-Id": {sessionID}}, "Body": rawRequest}
		correlated[sessionID] = h.intercept(mustJSON(t, request), true).(map[string]any)["Body"].([]byte)
	}
	if string(correlated["session-a"]) == string(correlated["session-b"]) {
		t.Fatal("identical requests received the same correlation ID")
	}
	for _, sessionID := range []string{"session-b", "session-a"} {
		response := map[string]any{
			"OriginalRequest":   correlated[sessionID],
			"TranslatedRequest": []byte(`{"input":[{"role":"user","content":"` + sessionID + `"}]}`),
			"Body":              completedChunk(sessionID),
		}
		h.captureResponse(mustJSON(t, response))
	}
	for _, sessionID := range []string{"session-a", "session-b"} {
		turn, err := h.store.LoadTurn(sessionID)
		if err != nil || !contains(turn.Request, sessionID) || !contains(turn.Output[0], sessionID) {
			t.Fatalf("session %s captured wrong turn: %#v err=%v", sessionID, turn, err)
		}
	}
}

func TestHandlerDoesNotMarkDirectOpenAIRequests(t *testing.T) {
	h := newPluginHandler()
	body := []byte(`{"input":[{"type":"compaction_trigger"}]}`)
	request := map[string]any{"SourceFormat": "openai-response", "Body": body}
	got := h.intercept(mustJSON(t, request), true).(map[string]any)["Body"].([]byte)
	if string(got) != string(body) {
		t.Fatalf("direct OpenAI request was modified: %s", got)
	}
}

func TestHandlerAppliesStoredArtifact(t *testing.T) {
	root := filepath.Join(t.TempDir(), "state")
	h := newPluginHandler()
	h.store = core.Store{Root: root}
	_ = h.store.Ensure()
	pending := core.Pending{SessionID: "session", Compaction: json.RawMessage(`{"type":"compaction","encrypted_content":"opaque"}`)}
	_ = h.store.SavePending(pending)
	_ = h.store.Promote("session", "known summary")
	body := []byte(`{"input":[{"role":"user","content":"This session is being continued from a previous conversation. known summary"},{"role":"user","content":"new"}]}`)
	result := h.normalizeRequest(mustJSON(t, map[string]any{"FromFormat": "claude", "Body": body})).(map[string]any)
	encoded := result["Body"].([]byte)
	if !json.Valid(encoded) || !contains(encoded, `"type":"compaction"`) || contains(encoded, "known summary") {
		t.Fatalf("artifact was not applied: %s", encoded)
	}
}

func TestRequestNormalizerRemovesPrivateCorrelationField(t *testing.T) {
	h := newPluginHandler()
	body := []byte(`{"model":"gpt","_claudex_request_id":"private","input":[]}`)
	result := h.normalizeRequest(mustJSON(t, map[string]any{"FromFormat": "claude", "Body": body})).(map[string]any)
	encoded := result["Body"].([]byte)
	if contains(encoded, requestIDField) {
		t.Fatalf("private request ID reached upstream body: %s", encoded)
	}
}

func TestPluginPayloadUsesBase64ByteEncoding(t *testing.T) {
	body := []byte(`{"ok":true}`)
	encoded := mustJSON(t, map[string]any{"Body": body})
	var wire map[string]any
	_ = json.Unmarshal(encoded, &wire)
	if wire["Body"] != base64.StdEncoding.EncodeToString(body) {
		t.Fatalf("unexpected byte encoding: %v", wire["Body"])
	}
}

func completedChunk(text string) []byte {
	item := map[string]any{
		"type": "response.output_item.done",
		"item": map[string]any{"type": "message", "role": "assistant", "content": []any{map[string]any{"type": "output_text", "text": text}}},
	}
	encoded, _ := json.Marshal(item)
	return []byte("data: " + string(encoded) + "\n\ndata: {\"type\":\"response.completed\"}\n\n")
}

func mustJSON(t *testing.T, value any) []byte {
	t.Helper()
	encoded, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	return encoded
}

func contains(body []byte, text string) bool {
	for i := 0; i+len(text) <= len(body); i++ {
		if string(body[i:i+len(text)]) == text {
			return true
		}
	}
	return false
}
