package core

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"time"
)

type Turn struct {
	Request json.RawMessage   `json:"request"`
	Output  []json.RawMessage `json:"output"`
}

type Pending struct {
	SessionID  string          `json:"session_id"`
	Compaction json.RawMessage `json:"compaction"`
	CreatedAt  time.Time       `json:"created_at"`
}

type Artifact struct {
	Summary    string          `json:"summary"`
	Compaction json.RawMessage `json:"compaction"`
	CreatedAt  time.Time       `json:"created_at"`
}

type Store struct{ Root string }

func (s Store) Ensure() error {
	for _, dir := range []string{s.Root, s.sessionsDir(), s.pendingDir(), s.artifactsDir()} {
		if err := os.MkdirAll(dir, 0o700); err != nil {
			return err
		}
		if err := os.Chmod(dir, 0o700); err != nil {
			return err
		}
	}
	return nil
}

func Hash(value string) string {
	sum := sha256.Sum256([]byte(value))
	return hex.EncodeToString(sum[:])
}

func (s Store) SaveTurn(sessionID string, turn Turn) error {
	if sessionID == "" || !json.Valid(turn.Request) {
		return fmt.Errorf("invalid captured turn")
	}
	return s.writeJSON(filepath.Join(s.sessionsDir(), Hash(sessionID)+".json"), turn)
}

func (s Store) LoadTurn(sessionID string) (Turn, error) {
	var turn Turn
	err := s.readJSON(filepath.Join(s.sessionsDir(), Hash(sessionID)+".json"), &turn)
	return turn, err
}

func (s Store) ClearPending(sessionID string) error {
	err := os.Remove(filepath.Join(s.pendingDir(), Hash(sessionID)+".json"))
	if os.IsNotExist(err) {
		return nil
	}
	return err
}

func (s Store) SavePending(value Pending) error {
	if value.SessionID == "" || !json.Valid(value.Compaction) {
		return fmt.Errorf("invalid pending compaction")
	}
	return s.writeJSON(filepath.Join(s.pendingDir(), Hash(value.SessionID)+".json"), value)
}

func (s Store) Promote(sessionID, summary string) error {
	if summary == "" {
		return fmt.Errorf("compact summary is empty")
	}
	var pending Pending
	path := filepath.Join(s.pendingDir(), Hash(sessionID)+".json")
	if err := s.readJSON(path, &pending); err != nil {
		return err
	}
	artifact := Artifact{Summary: summary, Compaction: pending.Compaction, CreatedAt: time.Now().UTC()}
	if err := s.writeJSON(filepath.Join(s.artifactsDir(), Hash(summary)+".json"), artifact); err != nil {
		return err
	}
	return os.Remove(path)
}

func (s Store) Artifacts() ([]Artifact, error) {
	entries, err := os.ReadDir(s.artifactsDir())
	if err != nil {
		return nil, err
	}
	result := make([]Artifact, 0, len(entries))
	for _, entry := range entries {
		if entry.IsDir() || filepath.Ext(entry.Name()) != ".json" {
			continue
		}
		var artifact Artifact
		if s.readJSON(filepath.Join(s.artifactsDir(), entry.Name()), &artifact) == nil && artifact.Summary != "" {
			result = append(result, artifact)
		}
	}
	return result, nil
}

func (s Store) Prune(olderThan time.Time, maxArtifacts int) error {
	if err := s.Ensure(); err != nil {
		return err
	}
	for _, dir := range []string{s.sessionsDir(), s.pendingDir()} {
		if err := pruneDir(dir, olderThan, 0); err != nil {
			return err
		}
	}
	if maxArtifacts < 1 {
		maxArtifacts = 100
	}
	return pruneDir(s.artifactsDir(), olderThan, maxArtifacts)
}

type storedFile struct {
	path    string
	modTime time.Time
}

func pruneDir(dir string, olderThan time.Time, keepNewest int) error {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	files := make([]storedFile, 0, len(entries))
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		info, infoErr := entry.Info()
		if infoErr != nil {
			continue
		}
		path := filepath.Join(dir, entry.Name())
		if info.ModTime().Before(olderThan) {
			_ = os.Remove(path)
			continue
		}
		files = append(files, storedFile{path: path, modTime: info.ModTime()})
	}
	if keepNewest == 0 || len(files) <= keepNewest {
		return nil
	}
	sort.Slice(files, func(i, j int) bool { return files[i].modTime.Before(files[j].modTime) })
	for _, file := range files[:len(files)-keepNewest] {
		_ = os.Remove(file.path)
	}
	return nil
}

func (s Store) sessionsDir() string  { return filepath.Join(s.Root, "sessions") }
func (s Store) pendingDir() string   { return filepath.Join(s.Root, "pending") }
func (s Store) artifactsDir() string { return filepath.Join(s.Root, "artifacts") }

func (s Store) readJSON(path string, target any) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(data, target)
}

func (s Store) writeJSON(path string, value any) error {
	if err := s.Ensure(); err != nil {
		return err
	}
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	tmp := fmt.Sprintf("%s.tmp.%d", path, os.Getpid())
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	if err := os.Chmod(tmp, 0o600); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, path)
}
