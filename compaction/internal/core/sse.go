package core

import (
	"bytes"
	"encoding/json"
)

const maxBufferedSSEBytes = 4 * 1024 * 1024

// SSEDecoder preserves incomplete server-sent events between response callbacks.
type SSEDecoder struct {
	buffer []byte
}

// Feed consumes an arbitrary response chunk and returns completed output events.
func (d *SSEDecoder) Feed(chunk []byte) (items []json.RawMessage, completed bool) {
	d.buffer = append(d.buffer, chunk...)
	d.buffer = bytes.ReplaceAll(d.buffer, []byte("\r\n"), []byte("\n"))
	for {
		end := bytes.Index(d.buffer, []byte("\n\n"))
		if end < 0 {
			break
		}
		block := append([]byte(nil), d.buffer[:end]...)
		d.buffer = d.buffer[end+2:]
		item, itemOK, eventCompleted := decodeSSEBlock(block)
		if itemOK {
			items = append(items, item)
		}
		completed = completed || eventCompleted
	}
	if len(d.buffer) > maxBufferedSSEBytes {
		d.buffer = nil
	}
	return items, completed
}

// OutputEvents decodes complete events from a self-contained SSE chunk.
func OutputEvents(chunk []byte) ([]json.RawMessage, bool) {
	decoder := SSEDecoder{}
	return decoder.Feed(chunk)
}

func decodeSSEBlock(block []byte) (json.RawMessage, bool, bool) {
	var payload []byte
	for _, line := range bytes.Split(block, []byte("\n")) {
		if !bytes.HasPrefix(line, []byte("data:")) {
			continue
		}
		value := bytes.TrimPrefix(line, []byte("data:"))
		value = bytes.TrimPrefix(value, []byte(" "))
		if len(payload) > 0 {
			payload = append(payload, '\n')
		}
		payload = append(payload, value...)
	}
	var event struct {
		Type string          `json:"type"`
		Item json.RawMessage `json:"item"`
	}
	if len(payload) == 0 || bytes.Equal(payload, []byte("[DONE]")) || json.Unmarshal(payload, &event) != nil {
		return nil, false, false
	}
	if event.Type == "response.completed" {
		return nil, false, true
	}
	if event.Type != "response.output_item.done" {
		return nil, false, false
	}
	item, ok := NormalizeOutputItem(event.Item)
	return item, ok, false
}
