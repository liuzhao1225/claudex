package core

import (
	"bytes"
	"encoding/json"
	"fmt"
	"strings"
)

const compactContinuationPrefix = "This session is being continued from a previous conversation"

func ApplyArtifact(body []byte, artifacts []Artifact) ([]byte, bool) {
	var request map[string]any
	if json.Unmarshal(body, &request) != nil {
		return body, false
	}
	input, ok := request["input"].([]any)
	if !ok {
		return body, false
	}
	match := leadingDevelopers(input)
	if match >= len(input) || !isCompactContinuation(input[match]) {
		return body, false
	}
	artifact, ok := longestMatchingArtifact(textFrom(input[match]), artifacts)
	if !ok {
		return body, false
	}
	replacement := make([]any, 0, match+1+len(input)-match-1)
	replacement = append(replacement, input[:match]...)
	var compaction any
	_ = json.Unmarshal(artifact.Compaction, &compaction)
	replacement = append(replacement, compaction)
	replacement = append(replacement, input[match+1:]...)
	request["input"] = replacement
	encoded, err := json.Marshal(request)
	if err != nil {
		return body, false
	}
	return encoded, true
}

func BuildCompactionRequest(turn Turn, sessionID, customInstructions string) ([]byte, error) {
	var request map[string]any
	if err := json.Unmarshal(turn.Request, &request); err != nil {
		return nil, err
	}
	input, ok := request["input"].([]any)
	if !ok {
		return nil, fmt.Errorf("translated request has no input array")
	}
	leading := leadingDevelopers(input)
	instructions := strings.TrimSpace(stringValue(request["instructions"]))
	for _, item := range input[:leading] {
		instructions = joinInstructions(instructions, textFrom(item))
	}
	if custom := strings.TrimSpace(customInstructions); custom != "" {
		instructions = joinInstructions(instructions, "Compaction requirement: "+custom)
	}
	compactionInput := append([]any(nil), input[leading:]...)
	for _, raw := range turn.Output {
		var item any
		if json.Unmarshal(raw, &item) == nil {
			compactionInput = append(compactionInput, item)
		}
	}
	compactionInput = withoutOrphanedFunctionCalls(compactionInput)
	compactionInput = append(compactionInput, map[string]any{"type": "compaction_trigger"})
	compactionRequest := map[string]any{
		"model":            request["model"],
		"input":            compactionInput,
		"instructions":     instructions,
		"stream":           true,
		"store":            false,
		"tool_choice":      "auto",
		"include":          []string{"reasoning.encrypted_content"},
		"prompt_cache_key": sessionID,
	}
	for _, key := range []string{"tools", "parallel_tool_calls", "reasoning", "text"} {
		if value, exists := request[key]; exists {
			compactionRequest[key] = value
		}
	}
	return json.Marshal(compactionRequest)
}

func withoutOrphanedFunctionCalls(input []any) []any {
	outputs := make(map[string]struct{})
	for _, item := range input {
		object, ok := item.(map[string]any)
		if !ok || object["type"] != "function_call_output" {
			continue
		}
		if callID, ok := object["call_id"].(string); ok && callID != "" {
			outputs[callID] = struct{}{}
		}
	}
	filtered := make([]any, 0, len(input))
	for _, item := range input {
		object, ok := item.(map[string]any)
		if !ok || object["type"] != "function_call" {
			filtered = append(filtered, item)
			continue
		}
		callID, _ := object["call_id"].(string)
		if _, complete := outputs[callID]; complete && callID != "" {
			filtered = append(filtered, item)
		}
	}
	return filtered
}

func ParseCompactionEvent(data []byte) (json.RawMessage, bool) {
	var event struct {
		Type string          `json:"type"`
		Item json.RawMessage `json:"item"`
	}
	if json.Unmarshal(data, &event) != nil || event.Type != "response.output_item.done" {
		return nil, false
	}
	if !validCompaction(event.Item) {
		return nil, false
	}
	return append(json.RawMessage(nil), event.Item...), true
}

func NormalizeOutputItem(raw json.RawMessage) (json.RawMessage, bool) {
	var item map[string]any
	if json.Unmarshal(raw, &item) != nil {
		return nil, false
	}
	typeName, _ := item["type"].(string)
	if typeName == "" || isCompactionControl(typeName) {
		return nil, false
	}
	delete(item, "id")
	delete(item, "status")
	encoded, err := json.Marshal(item)
	return encoded, err == nil
}

func isCompactionControl(typeName string) bool {
	switch typeName {
	case "compaction", "compaction_summary", "compaction_trigger":
		return true
	default:
		return false
	}
}

func isCompactContinuation(value any) bool {
	object, ok := value.(map[string]any)
	return ok && object["role"] == "user" && strings.Contains(textFrom(value), compactContinuationPrefix)
}

func longestMatchingArtifact(text string, artifacts []Artifact) (Artifact, bool) {
	var best Artifact
	for _, artifact := range artifacts {
		if len(artifact.Summary) <= len(best.Summary) || !strings.Contains(text, artifact.Summary) || !validCompaction(artifact.Compaction) {
			continue
		}
		best = artifact
	}
	return best, best.Summary != ""
}

func leadingDevelopers(input []any) int {
	count := 0
	for _, item := range input {
		object, ok := item.(map[string]any)
		if !ok || object["role"] != "developer" {
			break
		}
		count++
	}
	return count
}

func textFrom(value any) string {
	var result strings.Builder
	walkText(value, &result)
	return result.String()
}

func walkText(value any, result *strings.Builder) {
	switch typed := value.(type) {
	case string:
		result.WriteString(typed)
		result.WriteByte('\n')
	case []any:
		for _, child := range typed {
			walkText(child, result)
		}
	case map[string]any:
		for key, child := range typed {
			if key == "text" || key == "content" {
				walkText(child, result)
			}
		}
	}
}

func validCompaction(raw json.RawMessage) bool {
	var item struct {
		Type             string `json:"type"`
		EncryptedContent string `json:"encrypted_content"`
	}
	return json.Unmarshal(raw, &item) == nil && item.Type == "compaction" && item.EncryptedContent != ""
}

func stringValue(value any) string {
	text, _ := value.(string)
	return text
}

func joinInstructions(current, addition string) string {
	addition = strings.TrimSpace(addition)
	if addition == "" {
		return current
	}
	if current == "" {
		return addition
	}
	var result bytes.Buffer
	result.WriteString(current)
	result.WriteString("\n\n")
	result.WriteString(addition)
	return result.String()
}
