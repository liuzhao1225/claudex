package core

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

func TestStoreRoundTripAndPromotion(t *testing.T) {
	store := Store{Root: filepath.Join(t.TempDir(), "compaction")}
	turn := Turn{Request: json.RawMessage(`{"input":[]}`)}
	if err := store.SaveTurn("session", turn); err != nil {
		t.Fatal(err)
	}
	loaded, err := store.LoadTurn("session")
	if err != nil || string(loaded.Request) != string(turn.Request) {
		t.Fatalf("loaded turn = %s, err=%v", loaded.Request, err)
	}
	pending := Pending{SessionID: "session", Compaction: json.RawMessage(`{"type":"compaction","encrypted_content":"opaque"}`), CreatedAt: time.Now()}
	if err := store.SavePending(pending); err != nil {
		t.Fatal(err)
	}
	if err := store.Promote("session", "summary"); err != nil {
		t.Fatal(err)
	}
	artifacts, err := store.Artifacts()
	if err != nil || len(artifacts) != 1 || artifacts[0].Summary != "summary" {
		t.Fatalf("artifacts=%#v err=%v", artifacts, err)
	}
}

func TestStorePrunesOldSessionAndPendingFiles(t *testing.T) {
	store := Store{Root: filepath.Join(t.TempDir(), "compaction")}
	if err := store.SaveTurn("session", Turn{Request: json.RawMessage(`{"input":[]}`)}); err != nil {
		t.Fatal(err)
	}
	if err := store.SavePending(Pending{SessionID: "pending", Compaction: json.RawMessage(`{"type":"compaction","encrypted_content":"opaque"}`)}); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-48 * time.Hour)
	for _, path := range []string{
		filepath.Join(store.sessionsDir(), Hash("session")+".json"),
		filepath.Join(store.pendingDir(), Hash("pending")+".json"),
	} {
		if err := os.Chtimes(path, old, old); err != nil {
			t.Fatal(err)
		}
	}
	if err := store.Prune(time.Now().Add(-24*time.Hour), 100); err != nil {
		t.Fatal(err)
	}
	if _, err := store.LoadTurn("session"); !os.IsNotExist(err) {
		t.Fatalf("old session was not pruned: %v", err)
	}
}

func TestStoreUsesPrivateModes(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows does not enforce POSIX file modes")
	}
	store := Store{Root: filepath.Join(t.TempDir(), "compaction")}
	if err := store.SaveTurn("session", Turn{Request: json.RawMessage(`{"input":[]}`)}); err != nil {
		t.Fatal(err)
	}
	dirInfo, _ := os.Stat(store.Root)
	fileInfo, _ := os.Stat(filepath.Join(store.sessionsDir(), Hash("session")+".json"))
	if dirInfo.Mode().Perm() != 0o700 || fileInfo.Mode().Perm() != 0o600 {
		t.Fatalf("modes dir=%o file=%o", dirInfo.Mode().Perm(), fileInfo.Mode().Perm())
	}
}
