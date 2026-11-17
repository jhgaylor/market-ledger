package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func testApp(t *testing.T) *App {
	t.Helper()
	a := &App{
		dir:     t.TempDir(),
		logger:  log.New(io.Discard, "", 0),
		status:  map[string]string{},
		syncNow: make(chan struct{}, 1),
	}
	a.loadConfig()
	return a
}

func readConfigFile(t *testing.T, dir string) Config {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dir, "config.json"))
	if err != nil {
		t.Fatal(err)
	}
	var c Config
	if err := json.Unmarshal(b, &c); err != nil {
		t.Fatalf("config.json is not valid JSON: %v\n%s", err, b)
	}
	return c
}

func TestWriteAtomicConcurrent(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "sub", "out.json")
	var wg sync.WaitGroup
	for i := 0; i < 50; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			// Different lengths, so a torn or interleaved write would show up.
			b, _ := json.Marshal(map[string]string{"writer": fmt.Sprint(i), "pad": strings.Repeat("x", i*100)})
			if err := writeAtomic(path, b); err != nil {
				t.Error(err)
			}
		}(i)
	}
	wg.Wait()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var v map[string]string
	if err := json.Unmarshal(b, &v); err != nil {
		t.Fatalf("not valid JSON after concurrent writes: %v", err)
	}
	if fmt.Sprint(len(v["pad"])/100) != v["writer"] {
		t.Fatalf("file mixes writers: writer %s, pad %d", v["writer"], len(v["pad"]))
	}
	entries, _ := os.ReadDir(filepath.Dir(path))
	if len(entries) != 1 {
		var names []string
		for _, e := range entries {
			names = append(names, e.Name())
		}
		t.Fatalf("leftover files: %v", names)
	}
}

func TestLoadConfigMovesCorruptFileAside(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "config.json")
	if err := os.WriteFile(path, []byte(`{"install_id": "abc", `), 0o600); err != nil {
		t.Fatal(err)
	}
	a := &App{dir: dir, logger: log.New(io.Discard, "", 0)}
	a.loadConfig()
	if a.cfg.InstallID != "" || a.cfg.Server == "" || a.cfg.Uploaded == nil {
		t.Fatalf("unexpected config after a corrupt file: %+v", a.cfg)
	}
	if b, err := os.ReadFile(path + ".bad"); err != nil || !strings.Contains(string(b), "abc") {
		t.Fatalf("corrupt file not kept as config.json.bad: %v", err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("config.json should be gone until the next save: %v", err)
	}
}

func TestAddRootSkipsDuplicates(t *testing.T) {
	a := testApp(t)
	if !a.addRoot("/games/World of Warcraft") {
		t.Fatal("first add should be saved")
	}
	if a.addRoot("/games/World of Warcraft/") {
		t.Fatal("same folder added twice")
	}
	if got := readConfigFile(t, a.dir).Roots; len(got) != 1 {
		t.Fatalf("roots = %v", got)
	}
}

// The menu goroutine (start-at-login toggle, choosing a folder) runs alongside the background
// loop (registering, uploading, the 401 reset, the feed). Run them together under -race.
func TestConcurrentConfigChanges(t *testing.T) {
	// A fake WoW folder with many accounts, each with a saved MarketLedger.lua to upload.
	root := filepath.Join(t.TempDir(), "World of Warcraft")
	if err := os.MkdirAll(filepath.Join(root, flavor, "Interface", "AddOns", "MarketLedger"), 0o755); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-time.Minute)
	for i := 0; i < 40; i++ {
		sv := filepath.Join(root, flavor, "WTF", "Account", fmt.Sprintf("ACCT%02d", i), "SavedVariables")
		if err := os.MkdirAll(sv, 0o755); err != nil {
			t.Fatal(err)
		}
		f := filepath.Join(sv, "MarketLedger.lua")
		if err := os.WriteFile(f, []byte(fmt.Sprintf("MARKETLEDGER_DB = { n = %d }\n", i)), 0o644); err != nil {
			t.Fatal(err)
		}
		_ = os.Chtimes(f, old, old)
	}
	t.Setenv("MARKETLEDGER_WOW_ROOTS", root)

	var uploads, regs atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/api/installs":
			n := regs.Add(1)
			fmt.Fprintf(w, `{"ID":"id%d","Secret":"s%d"}`, n, n)
		case strings.HasPrefix(r.URL.Path, "/api/upload/"):
			// Turn some uploads away, as if the install had been removed.
			if uploads.Add(1)%7 == 0 {
				w.WriteHeader(401)
				return
			}
			w.WriteHeader(200)
		case r.URL.Path == "/api/feed.lua":
			w.Header().Set("ETag", fmt.Sprintf(`"%d"`, time.Now().UnixNano()))
			fmt.Fprint(w, "MARKETLEDGER_FEED = {}\n")
		default:
			w.WriteHeader(404)
		}
	}))
	defer srv.Close()
	t.Setenv("MARKETLEDGER_SERVER", srv.URL)

	a := testApp(t)
	var wg sync.WaitGroup
	wg.Add(2)
	go func() { // the background loop
		defer wg.Done()
		for i := 0; i < 5; i++ {
			_ = a.register()
			a.uploadChanged()
			a.refreshFeed()
			// Forget what was uploaded so the next pass writes the map again.
			_ = a.changeConfig(func(c *Config) { c.Uploaded = map[string]string{} })
		}
	}()
	go func() { // the menu
		defer wg.Done()
		for i := 0; i < 200; i++ {
			a.toggleNoLogin()
			a.addRoot(fmt.Sprintf("/picked/%d", i%10))
			_ = a.server() + a.installID()
		}
	}()
	wg.Wait()

	if uploads.Load() == 0 {
		t.Fatal("nothing was uploaded; the test didn't exercise the loop")
	}
	c := readConfigFile(t, a.dir)
	if len(c.Roots) != 10 {
		t.Fatalf("roots = %v, want 10 distinct", c.Roots)
	}
	if c.NoLogin { // toggled an even number of times
		t.Fatal("NoLogin should be back to false")
	}
	entries, _ := os.ReadDir(a.dir)
	for _, e := range entries {
		if strings.HasSuffix(e.Name(), ".tmp") {
			t.Fatalf("leftover temp file %s", e.Name())
		}
	}
}
