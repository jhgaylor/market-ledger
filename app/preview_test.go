package main

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// "Show what's sent" saves byte for byte what an upload sends, and sends nothing itself.
func TestPreviewMatchesUploadAndSendsNothing(t *testing.T) {
	var hits atomic.Int64
	bodies := map[string][]byte{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		var b bytes.Buffer
		_, _ = b.ReadFrom(r.Body)
		bodies[r.URL.Path] = b.Bytes()
	}))
	defer srv.Close()
	root := fakeRoot(t)
	in, err := os.ReadFile("testdata/auctionator-strip.lua")
	if err != nil {
		t.Fatal(err)
	}
	want, _ := os.ReadFile("testdata/auctionator-strip.want.lua")
	writeSaved(t, root, "Auctionator.lua", string(in))
	writeSaved(t, root, "MarketLedger.lua", "MARKETLEDGER_DB = {\n}\n")
	a := registeredApp(t, srv, root)

	dir, err := a.writePreview(time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if hits.Load() != 0 {
		t.Fatalf("the preview made %d request(s)", hits.Load())
	}
	if len(a.cfg.Uploaded) != 0 {
		t.Fatalf("the preview marked files uploaded: %v", a.cfg.Uploaded)
	}
	got, err := os.ReadFile(filepath.Join(dir, "ACCT - Auctionator.lua"))
	if err != nil || !bytes.Equal(got, want) {
		t.Fatalf("preview of Auctionator.lua = %q (%v), want the stripped fixture", got, err)
	}
	readme, _ := os.ReadFile(filepath.Join(dir, "README.txt"))
	if !strings.Contains(string(readme), "will be sent at the next sync") {
		t.Fatalf("README doesn't say the files are due:\n%s", readme)
	}

	// Now really upload, and compare with the preview.
	a.uploadChanged()
	for kind, name := range map[string]string{"auctionator": "Auctionator.lua", "marketledger": "MarketLedger.lua"} {
		saved, _ := os.ReadFile(filepath.Join(dir, "ACCT - "+name))
		if sent := bodies["/api/upload/"+kind]; !bytes.Equal(saved, sent) {
			t.Errorf("%s: preview %q, sent %q", name, saved, sent)
		}
	}

	// A second preview starts fresh and says they've been sent.
	_ = os.WriteFile(filepath.Join(dir, "stale.txt"), []byte("x"), 0o600)
	if _, err := a.writePreview(time.Now()); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(dir, "stale.txt")); !os.IsNotExist(err) {
		t.Error("an old preview's file was left behind")
	}
	readme, _ = os.ReadFile(filepath.Join(dir, "README.txt"))
	if !strings.Contains(string(readme), "already sent") {
		t.Errorf("README after upload:\n%s", readme)
	}
}
