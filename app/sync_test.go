package main

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// fakeRoot makes a WoW Forever folder with the addon installed and one account.
func fakeRoot(t *testing.T) string {
	t.Helper()
	root := filepath.Join(t.TempDir(), "World of Warcraft")
	for _, d := range []string{
		filepath.Join(addonsDir(root), "MarketLedger"),
		filepath.Join(root, flavor, "WTF", "Account", "ACCT", "SavedVariables"),
	} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	return root
}

// writeSaved writes a saved-variables file as if WoW saved it a minute ago.
func writeSaved(t *testing.T, root, name, content string) string {
	t.Helper()
	path := filepath.Join(root, flavor, "WTF", "Account", "ACCT", "SavedVariables", name)
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-time.Minute)
	_ = os.Chtimes(path, old, old)
	return path
}

func noJitter(t *testing.T) {
	t.Helper()
	saved := jitter
	jitter = func(d time.Duration) time.Duration { return d }
	t.Cleanup(func() { jitter = saved })
}

// An app that's registered with srv and looks only at root.
func registeredApp(t *testing.T, srv *httptest.Server, root string) *App {
	t.Helper()
	t.Setenv("MARKETLEDGER_SERVER", srv.URL)
	t.Setenv("MARKETLEDGER_WOW_ROOTS", root)
	a := testApp(t)
	a.cfg.InstallID, a.cfg.Secret = "id", "secret"
	return a
}

func TestBackoffProgression(t *testing.T) {
	noJitter(t)
	now := time.Date(2026, 11, 16, 12, 0, 0, 0, time.UTC)
	var b backoff
	want := []time.Duration{30 * time.Second, time.Minute, 2 * time.Minute, 4 * time.Minute,
		8 * time.Minute, 16 * time.Minute, 30 * time.Minute, 30 * time.Minute}
	for i, w := range want {
		if got := b.failed(now, errors.New("down")).Sub(now); got != w {
			t.Fatalf("failure %d: wait %v, want %v", i+1, got, w)
		}
		if b.ready(now.Add(w-time.Second)) || !b.ready(now.Add(w)) {
			t.Fatalf("failure %d: ready at the wrong time", i+1)
		}
	}
	for i := 0; i < 100; i++ { // no overflow however long it keeps failing
		b.failed(now, errors.New("down"))
	}
	if got := b.until().Sub(now); got != backoffMax {
		t.Fatalf("after many failures: wait %v, want %v", got, backoffMax)
	}
}

func TestJitterStaysNearTheDelay(t *testing.T) {
	for i := 0; i < 1000; i++ {
		d := jitter(time.Minute)
		if d < 45*time.Second || d >= 75*time.Second {
			t.Fatalf("jitter(1m) = %v", d)
		}
	}
}

func TestParseRetryAfter(t *testing.T) {
	now := time.Date(2026, 11, 16, 12, 0, 0, 0, time.UTC)
	for _, c := range []struct {
		in   string
		want time.Duration
	}{
		{"120", 2 * time.Minute},
		{" 5 ", 5 * time.Second},
		{now.Add(90 * time.Second).Format(http.TimeFormat), 90 * time.Second},
		{now.Add(-time.Hour).Format(http.TimeFormat), 0},
		{"999999999999", retryAfterMax},
		{"-3", 0},
		{"soon", 0},
		{"", 0},
	} {
		if got := parseRetryAfter(c.in, now); got != c.want {
			t.Errorf("parseRetryAfter(%q) = %v, want %v", c.in, got, c.want)
		}
	}
}

// uploadServer answers uploads with status (and the given headers) and counts them.
func uploadServer(t *testing.T, status *atomic.Int64, hdr http.Header) (*httptest.Server, *atomic.Int64) {
	t.Helper()
	var n atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.URL.Path, "/api/upload/") {
			w.WriteHeader(404)
			return
		}
		n.Add(1)
		for k, v := range hdr {
			w.Header()[k] = v
		}
		w.WriteHeader(int(status.Load()))
		fmt.Fprint(w, "no")
	}))
	t.Cleanup(srv.Close)
	return srv, &n
}

func TestFailedUploadBacksOff(t *testing.T) {
	noJitter(t)
	var status atomic.Int64
	status.Store(500)
	srv, uploads := uploadServer(t, &status, nil)
	root := fakeRoot(t)
	path := writeSaved(t, root, "MarketLedger.lua", "MARKETLEDGER_DB = { n = 1 }\n")
	a := registeredApp(t, srv, root)

	a.uploadChanged()
	a.uploadChanged()
	a.uploadChanged()
	if n := uploads.Load(); n != 1 {
		t.Fatalf("%d uploads while backing off, want 1", n)
	}
	a.retry.retryNow() // "Sync now"
	a.uploadChanged()
	if n := uploads.Load(); n != 2 {
		t.Fatalf("%d uploads after Sync now, want 2", n)
	}
	if b := a.retry.uploads[path]; b == nil || b.fails != 2 || !b.next.After(time.Now().Add(50*time.Second)) {
		t.Fatalf("second failure should wait about a minute: %+v", b)
	}

	status.Store(200)
	a.retry.retryNow()
	a.uploadChanged()
	if n := uploads.Load(); n != 3 || a.uploadedHash(path) == "" {
		t.Fatalf("uploads %d, uploaded hash %q: the retry should have gone through", n, a.uploadedHash(path))
	}
	if _, ok := a.retry.uploads[path]; ok {
		t.Fatal("backoff not cleared after a success")
	}
	a.uploadChanged()
	if n := uploads.Load(); n != 3 {
		t.Fatalf("an unchanged file was sent again (%d uploads)", n)
	}
}

func TestRejectedUploadNotResentUntilFileChanges(t *testing.T) {
	var status atomic.Int64
	status.Store(413)
	srv, uploads := uploadServer(t, &status, nil)
	root := fakeRoot(t)
	path := writeSaved(t, root, "MarketLedger.lua", "MARKETLEDGER_DB = { n = 1 }\n")
	a := registeredApp(t, srv, root)

	a.uploadChanged()
	a.retry.retryNow() // even "Sync now" doesn't resend what was turned away
	a.uploadChanged()
	if n := uploads.Load(); n != 1 {
		t.Fatalf("%d uploads of a rejected file, want 1", n)
	}
	if !strings.Contains(a.status["upload"], "couldn't read it") { // 413: an outcome, "malformed"
		t.Fatalf("status %q", a.status["upload"])
	}

	// Rewritten with the same content (a new modification time): still the same hash, not sent.
	writeSaved(t, root, "MarketLedger.lua", "MARKETLEDGER_DB = { n = 1 }\n")
	future := time.Now().Add(-30 * time.Second)
	_ = os.Chtimes(path, future, future)
	a.uploadChanged()
	if n := uploads.Load(); n != 1 {
		t.Fatalf("same content resent after a rewrite (%d uploads)", n)
	}

	status.Store(200)
	writeSaved(t, root, "MarketLedger.lua", "MARKETLEDGER_DB = { n = 2 }\n")
	a.uploadChanged()
	if n := uploads.Load(); n != 2 || a.uploadedHash(path) == "" {
		t.Fatalf("changed file: %d uploads, uploaded %q", n, a.uploadedHash(path))
	}
}

func TestUploadHonoursRetryAfter(t *testing.T) {
	noJitter(t)
	for _, code := range []int64{429, 503} {
		t.Run(fmt.Sprint(code), func(t *testing.T) {
			var status atomic.Int64
			status.Store(code)
			srv, uploads := uploadServer(t, &status, http.Header{"Retry-After": {"3600"}})
			root := fakeRoot(t)
			path := writeSaved(t, root, "MarketLedger.lua", "MARKETLEDGER_DB = {}\n")
			a := registeredApp(t, srv, root)

			a.uploadChanged()
			a.retry.retryNow() // "Sync now" doesn't override the server's Retry-After
			a.uploadChanged()
			if n := uploads.Load(); n != 1 {
				t.Fatalf("%d uploads, want 1", n)
			}
			b := a.retry.uploads[path]
			if b == nil || b.until().Before(time.Now().Add(59*time.Minute)) {
				t.Fatalf("not waiting for Retry-After: %+v", b)
			}
		})
	}
}

func TestRegisterBacksOff(t *testing.T) {
	noJitter(t)
	var regs atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if regs.Add(1) <= 2 {
			w.Header().Set("Retry-After", "60")
			w.WriteHeader(429)
			return
		}
		fmt.Fprint(w, `{"ID":"new","Secret":"s"}`)
	}))
	defer srv.Close()
	t.Setenv("MARKETLEDGER_SERVER", srv.URL)
	a := testApp(t)

	if err := a.register(); err == nil {
		t.Fatal("expected an error")
	}
	err := a.register()
	if err == nil || !strings.Contains(err.Error(), "trying again at") {
		t.Fatalf("second call: %v", err)
	}
	if n := regs.Load(); n != 1 {
		t.Fatalf("%d registrations while waiting, want 1", n)
	}
	a.retry.retryNow()
	if a.register() == nil || regs.Load() != 1 {
		t.Fatal("Sync now skipped the server's Retry-After")
	}

	// Once the wait is over it tries again, and a success clears the backoff.
	a.retry.register.hold, a.retry.register.next = time.Time{}, time.Time{}
	_ = a.register() // the second 429
	a.retry.register.hold, a.retry.register.next = time.Time{}, time.Time{}
	if err := a.register(); err != nil || a.installID() != "new" {
		t.Fatalf("register: %v, id %q", err, a.installID())
	}
	if a.retry.register.fails != 0 {
		t.Fatal("backoff not cleared after registering")
	}
}

func TestFeedETagSavedOnlyWhenEveryFolderWritten(t *testing.T) {
	var gets atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gets.Add(1)
		if r.Header.Get("If-None-Match") == `"v1"` {
			w.WriteHeader(304)
			return
		}
		w.Header().Set("ETag", `"v1"`)
		fmt.Fprint(w, "MARKETLEDGER_FEED = {}\n")
	}))
	defer srv.Close()
	good, bad := fakeRoot(t), fakeRoot(t)
	// In the second folder, Data is a file, so the feed can't be written there.
	blocker := filepath.Join(addonsDir(bad), "MarketLedger", "Data")
	if err := os.WriteFile(blocker, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("MARKETLEDGER_SERVER", srv.URL)
	t.Setenv("MARKETLEDGER_WOW_ROOTS", good+string(os.PathListSeparator)+bad)
	a := testApp(t)

	a.refreshFeed()
	if _, err := os.Stat(filepath.Join(addonsDir(good), "MarketLedger", "Data", "Feed.lua")); err != nil {
		t.Fatalf("feed not written in the good folder: %v", err)
	}
	if a.feedETag() != "" {
		t.Fatalf("ETag saved though a folder wasn't written: %q", a.feedETag())
	}

	// The folder recovers: the next check downloads again (no 304) and writes both.
	_ = os.Remove(blocker)
	a.refreshFeed()
	if _, err := os.Stat(filepath.Join(addonsDir(bad), "MarketLedger", "Data", "Feed.lua")); err != nil {
		t.Fatalf("feed not written in the recovered folder: %v", err)
	}
	if a.feedETag() != `"v1"` || readConfigFile(t, a.dir).FeedETag != `"v1"` {
		t.Fatalf("ETag not saved once every folder was written: %q", a.feedETag())
	}
	a.refreshFeed()
	if gets.Load() != 3 || !strings.Contains(a.status["feed"], "up to date") {
		t.Fatalf("third check should be a 304: %q", a.status["feed"])
	}
}

func TestFeedRewrittenWhenTheCopyOnDiskChanges(t *testing.T) {
	const feed = "MARKETLEDGER_FEED = { version = 1 }\n"
	var conditional atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("If-None-Match") == `"v1"` {
			conditional.Add(1)
			w.WriteHeader(304)
			return
		}
		w.Header().Set("ETag", `"v1"`)
		fmt.Fprint(w, feed)
	}))
	defer srv.Close()
	root := fakeRoot(t)
	path := filepath.Join(addonsDir(root), "MarketLedger", "Data", "Feed.lua")
	t.Setenv("MARKETLEDGER_SERVER", srv.URL)
	t.Setenv("MARKETLEDGER_WOW_ROOTS", root)
	a := testApp(t)
	read := func() string {
		t.Helper()
		b, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}

	a.refreshFeed()
	if read() != feed || readConfigFile(t, a.dir).FeedSHA == "" {
		t.Fatalf("feed not written, or its hash not saved")
	}
	a.refreshFeed()
	if conditional.Load() != 1 {
		t.Fatalf("an untouched feed should be a 304")
	}

	// An addon manager puts back the folder from its zip, with its own Data/Feed.lua.
	if err := os.WriteFile(path, []byte("MARKETLEDGER_FEED = nil\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	a.refreshFeed()
	if read() != feed || conditional.Load() != 1 {
		t.Fatalf("a replaced feed wasn't rewritten: %q", read())
	}

	// ...or without one at all.
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	a.refreshFeed()
	if read() != feed || conditional.Load() != 1 {
		t.Fatalf("a missing feed wasn't rewritten")
	}

	// A config from before the hash was kept downloads once, then settles into 304s.
	_ = a.changeConfig(func(c *Config) { c.FeedSHA = "" })
	a.refreshFeed()
	a.refreshFeed()
	if conditional.Load() != 2 {
		t.Fatalf("expected one full download then a 304, got %d 304s", conditional.Load())
	}
}

func TestOversizedFeedIsAnError(t *testing.T) {
	saved := maxFeed
	maxFeed = 1000
	t.Cleanup(func() { maxFeed = saved })
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("ETag", `"big"`)
		// The marker the app looks for is within the cap; the rest would be cut off.
		fmt.Fprint(w, "MARKETLEDGER_FEED = {\n"+strings.Repeat("-- padding\n", 200)+"}\n")
	}))
	defer srv.Close()
	root := fakeRoot(t)
	t.Setenv("MARKETLEDGER_SERVER", srv.URL)
	t.Setenv("MARKETLEDGER_WOW_ROOTS", root)
	a := testApp(t)

	a.refreshFeed()
	if _, err := os.Stat(filepath.Join(addonsDir(root), "MarketLedger", "Data", "Feed.lua")); !os.IsNotExist(err) {
		t.Fatalf("a truncated feed was written: %v", err)
	}
	if a.feedETag() != "" || !strings.Contains(a.status["feed"], "incomplete") {
		t.Fatalf("etag %q, status %q", a.feedETag(), a.status["feed"])
	}
}

// addonZip builds an addon download with the given version.
func addonZip(t *testing.T, ver string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	f, err := zw.Create("MarketLedger/MarketLedger.toc")
	if err != nil {
		t.Fatal(err)
	}
	fmt.Fprintf(f, "## Title: Market Ledger\n## Version: %s\n", ver)
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestAddonChecksum(t *testing.T) {
	zipData := addonZip(t, "1.2.3")
	sum := sha256.Sum256(zipData)
	good := hex.EncodeToString(sum[:])
	for _, c := range []struct {
		name, versionJSON string
		installed         bool
	}{
		{"matching", `{"version":"1.2.3","sha256":"` + strings.ToUpper(good) + `"}`, true},
		{"mismatch", `{"version":"1.2.3","sha256":"` + strings.Repeat("0", 64) + `"}`, false},
		{"older server without a checksum", `{"version":"1.2.3"}`, true},
	} {
		t.Run(c.name, func(t *testing.T) {
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/downloads/version.json":
					fmt.Fprint(w, c.versionJSON)
				case "/downloads/MarketLedger.zip":
					_, _ = w.Write(zipData)
				default:
					w.WriteHeader(404)
				}
			}))
			defer srv.Close()
			root := fakeRoot(t)
			t.Setenv("MARKETLEDGER_SERVER", srv.URL)
			t.Setenv("MARKETLEDGER_WOW_ROOTS", root)
			a := testApp(t)

			a.ensureAddon()
			got := installedAddonVersion(root)
			if c.installed && got != "1.2.3" {
				t.Fatalf("not installed (have %q): %s", got, a.status["addon"])
			}
			if !c.installed {
				if got != "" {
					t.Fatalf("installed %q despite a checksum mismatch", got)
				}
				if !strings.Contains(a.status["addon"], "checksum") {
					t.Fatalf("status %q", a.status["addon"])
				}
			}
		})
	}
}

func TestVersionRefusedShowsReason(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusUpgradeRequired)
		fmt.Fprint(w, `{"error":"This version of the Market Ledger app (0.4.2) can't upload any more. Update the app."}`)
	}))
	t.Cleanup(srv.Close)
	root := fakeRoot(t)
	writeSaved(t, root, "MarketLedger.lua", "MARKETLEDGER_DB = { n = 1 }\n")
	a := registeredApp(t, srv, root)

	a.uploadChanged()
	if got, want := a.status["upload"], "This version of the Market Ledger app (0.4.2) can't upload any more. Update the app."; got != want {
		t.Fatalf("status %q, want %q", got, want)
	}
	if a.installID() == "" {
		t.Fatal("a refused version must keep its registration")
	}
}
