package core

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestRemoteClientReturnsOpaqueCompaction(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		if request.URL.Path != "/v1/responses" || request.Header.Get("Authorization") != "Bearer secret" {
			t.Fatalf("unexpected request: %s", request.URL.Path)
		}
		body, _ := io.ReadAll(request.Body)
		if !strings.Contains(string(body), "compaction_trigger") {
			t.Fatal("request did not contain compaction trigger")
		}
		response.Header().Set("Content-Type", "text/event-stream")
		_, _ = io.WriteString(response, "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"compaction\",\"encrypted_content\":\"opaque\"}}\n\n")
	}))
	defer server.Close()
	client := RemoteClient{BaseURL: server.URL, Token: "secret", Client: server.Client()}
	item, err := client.Compact(context.Background(), []byte(`{"input":[{"type":"compaction_trigger"}]}`))
	if err != nil || !strings.Contains(string(item), "opaque") {
		t.Fatalf("item=%s err=%v", item, err)
	}
}

func TestRemoteClientRejectsMissingCompaction(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(response http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(response, "data: {\"type\":\"response.completed\"}\n\n")
	}))
	defer server.Close()
	client := RemoteClient{BaseURL: server.URL, Token: "secret", Client: server.Client()}
	if _, err := client.Compact(context.Background(), []byte(`{}`)); err == nil {
		t.Fatal("expected missing compaction error")
	}
}
