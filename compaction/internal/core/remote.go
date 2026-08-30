package core

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"
)

type RemoteClient struct {
	BaseURL string
	Token   string
	Client  *http.Client
}

func (c RemoteClient) Compact(ctx context.Context, body []byte) (json.RawMessage, error) {
	endpoint := strings.TrimRight(c.BaseURL, "/") + "/v1/responses"
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	request.Header.Set("Authorization", "Bearer "+c.Token)
	request.Header.Set("Content-Type", "application/json")
	response, err := c.client().Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 4096))
		return nil, fmt.Errorf("remote compaction returned HTTP %d", response.StatusCode)
	}
	scanner := bufio.NewScanner(response.Body)
	scanner.Buffer(make([]byte, 4096), 16*1024*1024)
	var compaction json.RawMessage
	for scanner.Scan() {
		line := scanner.Bytes()
		if !bytes.HasPrefix(line, []byte("data: ")) {
			continue
		}
		if item, ok := ParseCompactionEvent(line[6:]); ok {
			compaction = item
		}
	}
	if err := scanner.Err(); err != nil {
		return nil, err
	}
	if len(compaction) == 0 {
		return nil, fmt.Errorf("remote compaction returned no opaque item")
	}
	return compaction, nil
}

func (c RemoteClient) client() *http.Client {
	if c.Client != nil {
		return c.Client
	}
	return &http.Client{Timeout: 2 * time.Minute}
}
