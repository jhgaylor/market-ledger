package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestUploadLine(t *testing.T) {
	now := time.Date(2026, 11, 17, 10, 45, 0, 0, time.Local)
	at := time.Date(2026, 11, 17, 10, 42, 0, 0, time.Local)
	for _, c := range []struct {
		name string
		in   map[string]UploadOutcome
		want string
	}{
		{"none", nil, ""},
		{"one", map[string]UploadOutcome{"auctionator": {At: at, Outcome: outcomeAccepted, Message: "37 new prices"}},
			"Last upload 10:42: 37 new prices"},
		{"same sync, newest first", map[string]UploadOutcome{
			"auctionator":  {At: at, Outcome: outcomeAccepted, Message: "37 new prices"},
			"marketledger": {At: at.Add(time.Second), Outcome: outcomeNothingNew, Message: "nothing new"},
		}, "Last upload 10:42: nothing new (addon), 37 new prices (Auctionator)"},
		{"an older one is left out", map[string]UploadOutcome{
			"auctionator":  {At: at.Add(-time.Hour), Outcome: outcomeAccepted, Message: "37 new prices"},
			"marketledger": {At: at, Outcome: outcomeAccepted, Message: "1 new scan"},
		}, "Last upload 10:42: 1 new scan (addon)"},
		{"a refused version alone", map[string]UploadOutcome{
			"auctionator":  {At: at, Outcome: outcomeAccepted, Message: "37 new prices"},
			"marketledger": {At: at, Outcome: outcomeVersionRefused, Message: "This version of the addon can't upload any more."},
		}, "This version of the addon can't upload any more."},
		{"another day", map[string]UploadOutcome{"auctionator": {At: at.AddDate(0, 0, -2), Outcome: outcomeBusy, Message: "server busy"}},
			"Last upload Nov 15 10:42: server busy"},
	} {
		if got := uploadLine(c.in, now); got != c.want {
			t.Errorf("%s: %q, want %q", c.name, got, c.want)
		}
	}
}

// replyServer answers uploads with status and body.
func replyServer(t *testing.T, status int, body string) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		fmt.Fprint(w, body)
	}))
	t.Cleanup(srv.Close)
	return srv
}

func TestUploadOutcomeShownAndKept(t *testing.T) {
	srv := replyServer(t, 200, `{"id":7,"summary":{},"outcome":"accepted","new":37,"message":"37 new prices"}`)
	root := fakeRoot(t)
	writeSaved(t, root, "Auctionator.lua", "AUCTIONATOR_PRICE_DATABASE = { x = 1 }\n")
	a := registeredApp(t, srv, root)

	a.uploadChanged()
	if got := a.status["upload"]; !strings.HasPrefix(got, "Last upload ") || !strings.HasSuffix(got, ": 37 new prices") {
		t.Fatalf("status %q", got)
	}
	o := a.cfg.LastUploads["auctionator"]
	if o.Outcome != outcomeAccepted || o.Message != "37 new prices" || o.At.IsZero() {
		t.Fatalf("saved outcome %+v", o)
	}

	// After a restart the menu shows it again before anything new is uploaded.
	b := testApp(t)
	b.dir = a.dir
	b.loadConfig()
	if got := b.lastUploadLine(); got != a.status["upload"] {
		t.Fatalf("after a restart %q, want %q", got, a.status["upload"])
	}
}

func TestUploadOutcomeFromAnOlderServer(t *testing.T) {
	srv := replyServer(t, 200, `{"duplicate":true}`)
	root := fakeRoot(t)
	writeSaved(t, root, "MarketLedger.lua", "MARKETLEDGER_DB = { n = 1 }\n")
	a := registeredApp(t, srv, root)

	a.uploadChanged()
	if got := a.status["upload"]; !strings.HasSuffix(got, ": nothing new") {
		t.Fatalf("status %q", got)
	}
}

func TestBusyIsAnOutcome(t *testing.T) {
	noJitter(t)
	srv := replyServer(t, 503, `{"error":"too many uploads at once; try again shortly","outcome":"busy"}`)
	root := fakeRoot(t)
	path := writeSaved(t, root, "MarketLedger.lua", "MARKETLEDGER_DB = { n = 1 }\n")
	a := registeredApp(t, srv, root)

	a.uploadChanged()
	if got := a.status["upload"]; !strings.HasSuffix(got, ": server busy, sending it again later") {
		t.Fatalf("status %q", got)
	}
	if a.retry.isRejected(path, a.retry.seen[path].hash) || a.retry.uploads[path] == nil {
		t.Fatal("busy should be retried later, not turned away")
	}
}
