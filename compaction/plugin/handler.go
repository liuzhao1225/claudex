package main

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/liuzhao1225/claudex/compaction/internal/core"
)

const requestIDField = "_claudex_request_id"

var handler = newPluginHandler()

type envelope struct {
	OK     bool `json:"ok"`
	Result any  `json:"result,omitempty"`
}

type lifecycleRequest struct {
	ConfigYAML []byte `json:"config_yaml"`
}

type payloadRequest struct {
	FromFormat        string `json:"FromFormat"`
	ToFormat          string `json:"ToFormat"`
	Body              []byte `json:"Body"`
	OriginalRequest   []byte `json:"OriginalRequest"`
	TranslatedRequest []byte `json:"TranslatedRequest"`
}

type interceptRequest struct {
	SourceFormat string      `json:"SourceFormat"`
	Headers      http.Header `json:"Headers"`
	Body         []byte      `json:"Body"`
}

type sessionRef struct {
	id     string
	seenAt time.Time
}

type pluginHandler struct {
	mu       sync.Mutex
	store    core.Store
	sessions map[string]sessionRef
	outputs  map[string][]json.RawMessage
	streams  map[string]*core.SSEDecoder
}

func newPluginHandler() *pluginHandler {
	return &pluginHandler{
		sessions: make(map[string]sessionRef),
		outputs:  make(map[string][]json.RawMessage),
		streams:  make(map[string]*core.SSEDecoder),
	}
}

func (h *pluginHandler) call(method string, raw []byte) any {
	switch method {
	case "plugin.register", "plugin.reconfigure":
		h.configure(raw)
		return registration()
	case "request.intercept_before":
		return h.intercept(raw, true)
	case "request.intercept_after":
		return h.intercept(raw, false)
	case "request.normalize":
		return h.normalizeRequest(raw)
	case "response.normalize_before":
		return h.captureResponse(raw)
	default:
		return struct{}{}
	}
}

func (h *pluginHandler) configure(raw []byte) {
	var request lifecycleRequest
	if json.Unmarshal(raw, &request) != nil {
		return
	}
	root := yamlScalar(request.ConfigYAML, "state_dir")
	if root == "" {
		return
	}
	store := core.Store{Root: root}
	if store.Ensure() != nil {
		return
	}
	h.mu.Lock()
	h.store = store
	h.mu.Unlock()
}

func (h *pluginHandler) intercept(raw []byte, addRequestID bool) any {
	var request interceptRequest
	if json.Unmarshal(raw, &request) != nil {
		return map[string]any{}
	}
	if addRequestID && request.SourceFormat == "claude" {
		request.Body = withRequestID(request.Body, newRequestID())
	}
	requestID := requestIDFrom(request.Body)
	sessionID := headerValue(request.Headers, "X-Claude-Code-Session-Id")
	if sessionID != "" && requestID != "" {
		h.remember(requestID, sessionID)
	}
	return map[string]any{"Headers": request.Headers, "Body": request.Body}
}

func (h *pluginHandler) normalizeRequest(raw []byte) any {
	var request payloadRequest
	if json.Unmarshal(raw, &request) != nil {
		return map[string]any{}
	}
	body := withoutRequestID(request.Body)
	h.mu.Lock()
	store := h.store
	h.mu.Unlock()
	if store.Root != "" && request.FromFormat == "claude" {
		if artifacts, err := store.Artifacts(); err == nil {
			if replaced, ok := core.ApplyArtifact(body, artifacts); ok {
				body = replaced
			}
		}
	}
	return map[string]any{"Body": body}
}

func (h *pluginHandler) captureResponse(raw []byte) any {
	var request payloadRequest
	if json.Unmarshal(raw, &request) != nil {
		return map[string]any{}
	}
	requestID := requestIDFrom(request.OriginalRequest)
	h.mu.Lock()
	reference := h.sessions[requestID]
	store := h.store
	if reference.id == "" || store.Root == "" {
		h.mu.Unlock()
		return map[string]any{"Body": request.Body}
	}
	decoder := h.streams[requestID]
	if decoder == nil {
		decoder = &core.SSEDecoder{}
		h.streams[requestID] = decoder
	}
	items, completed := decoder.Feed(request.Body)
	h.outputs[requestID] = append(h.outputs[requestID], items...)
	output := append([]json.RawMessage(nil), h.outputs[requestID]...)
	if completed {
		delete(h.outputs, requestID)
		delete(h.sessions, requestID)
		delete(h.streams, requestID)
	}
	h.mu.Unlock()
	if completed {
		_ = store.SaveTurn(reference.id, core.Turn{Request: request.TranslatedRequest, Output: output})
	}
	return map[string]any{"Body": request.Body}
}

func (h *pluginHandler) remember(requestID, sessionID string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	cutoff := time.Now().Add(-10 * time.Minute)
	for existing, reference := range h.sessions {
		if reference.seenAt.Before(cutoff) || len(h.sessions) > 1024 {
			delete(h.sessions, existing)
			delete(h.outputs, existing)
			delete(h.streams, existing)
		}
	}
	h.sessions[requestID] = sessionRef{id: sessionID, seenAt: time.Now()}
}

func (h *pluginHandler) reset() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.sessions = make(map[string]sessionRef)
	h.outputs = make(map[string][]json.RawMessage)
	h.streams = make(map[string]*core.SSEDecoder)
}

func newRequestID() string {
	value := make([]byte, 16)
	if _, err := rand.Read(value); err != nil {
		return ""
	}
	return hex.EncodeToString(value)
}

func withRequestID(body []byte, requestID string) []byte {
	if requestID == "" {
		return body
	}
	var request map[string]any
	if json.Unmarshal(body, &request) != nil {
		return body
	}
	request[requestIDField] = requestID
	encoded, err := json.Marshal(request)
	if err != nil {
		return body
	}
	return encoded
}

func requestIDFrom(body []byte) string {
	var request map[string]json.RawMessage
	if json.Unmarshal(body, &request) != nil {
		return ""
	}
	var requestID string
	_ = json.Unmarshal(request[requestIDField], &requestID)
	return requestID
}

func withoutRequestID(body []byte) []byte {
	var request map[string]any
	if json.Unmarshal(body, &request) != nil {
		return body
	}
	if _, exists := request[requestIDField]; !exists {
		return body
	}
	delete(request, requestIDField)
	encoded, err := json.Marshal(request)
	if err != nil {
		return body
	}
	return encoded
}

func headerValue(headers http.Header, wanted string) string {
	for name, values := range headers {
		if strings.EqualFold(name, wanted) && len(values) > 0 {
			return strings.TrimSpace(values[0])
		}
	}
	return ""
}

func yamlScalar(data []byte, key string) string {
	prefix := key + ":"
	for _, line := range strings.Split(string(data), "\n") {
		trimmed := strings.TrimSpace(line)
		if !strings.HasPrefix(trimmed, prefix) {
			continue
		}
		value := strings.TrimSpace(strings.TrimPrefix(trimmed, prefix))
		return strings.Trim(value, "\"'")
	}
	return ""
}

func registration() any {
	return map[string]any{
		"schema_version": 1,
		"metadata": map[string]any{
			"Name": "claudex-compaction", "Version": "0.2.0", "Author": "Claudex",
			"GitHubRepository": "https://github.com/liuzhao1225/claudex",
			"Logo":             "https://github.com/liuzhao1225/claudex", "ConfigFields": []any{},
		},
		"capabilities": map[string]any{
			"request_interceptor": true, "request_normalizer": true, "response_before_translator": true,
		},
	}
}
