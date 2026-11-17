// Market Ledger: the companion app for the Market Ledger addon.
//
// It sits in the menu bar (Mac) or system tray (Windows) and, in the background:
//   - finds WoW Forever and installs or updates the Market Ledger addon in it,
//   - uploads your Auctionator scans whenever the game saves them,
//   - downloads the guild's merged prices and writes them into the addon (Data/Feed.lua),
//     so in-game price checks use everyone's latest scans.
//
// It registers itself with the server on first run: no account or token to set up.
package main

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"log"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"fyne.io/systray"
	"github.com/ncruces/zenity"
)

var version = "dev" // set at build time: -ldflags "-X main.version=1.2.3"

const defaultServer = "https://goblin.trading"

// Earlier versions saved this address in their settings; it still works, but move them over.
const oldDefaultServer = "https://wow-market.apps.inevitable.fyi"

//go:embed icon.png
var iconPNG []byte

//go:embed icon.ico
var iconICO []byte

type Config struct {
	Server    string            `json:"server"`
	InstallID string            `json:"install_id"`
	Secret    string            `json:"secret"`
	Roots     []string          `json:"wow_roots,omitempty"` // folders the user picked
	FeedETag  string            `json:"feed_etag,omitempty"`
	FeedSHA   string            `json:"feed_sha256,omitempty"` // sha256 of the feed last written (see feedOnDiskOK)
	Uploaded  map[string]string `json:"uploaded"`              // file path -> sha256 last uploaded
	NoLogin   bool              `json:"no_start_at_login,omitempty"`
	// What happened to the last upload of each kind (outcome.go), for the menu.
	LastUploads map[string]UploadOutcome `json:"last_uploads,omitempty"`
}

type App struct {
	// cfgMu guards cfg. The menu goroutine and the background loop both read and change it.
	// Hold it only briefly: never across network calls, UI calls or a.mu. saveMu orders saves
	// so a later snapshot is never overwritten by an earlier one; it's taken before cfgMu.
	cfgMu  sync.Mutex
	saveMu sync.Mutex
	cfg    Config

	mu       sync.Mutex // guards status, items and lastRoot
	dir      string
	logger   *log.Logger
	status   map[string]string
	items    map[string]*systray.MenuItem
	syncNow  chan struct{}
	checkNow chan struct{} // ask appUpdateLoop to check for a newer app now
	lastRoot []string
	update   *systray.MenuItem

	retry retryState // failed registrations and uploads, and when to try them again
}

const lockAddr = "127.0.0.1:47613"

func main() {
	// "--quit" asks a running copy to exit (the Windows installer uses it before replacing the app).
	if len(os.Args) > 1 && os.Args[1] == "--quit" {
		if c, err := net.DialTimeout("tcp", lockAddr, 2*time.Second); err == nil {
			_, _ = c.Write([]byte("quit\n"))
			_ = c.Close()
			time.Sleep(1500 * time.Millisecond)
		}
		return
	}
	if handled := maybeSelfInstall(); handled {
		return
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		dir = os.TempDir()
	}
	dir = filepath.Join(dir, "MarketLedger")
	if d := os.Getenv("MARKETLEDGER_CONFIG_DIR"); d != "" { // development
		dir = d
	}
	_ = os.MkdirAll(dir, 0o700)

	// One copy at a time: the second one just exits.
	// One copy at a time. If one's already running, ask it to quit and take over (so opening a
	// newer version, or an update, replaces the old one); a copy too old to answer keeps running.
	lock, err := net.Listen("tcp", lockAddr)
	if err != nil {
		if c, derr := net.DialTimeout("tcp", lockAddr, 2*time.Second); derr == nil {
			_, _ = c.Write([]byte("quit\n"))
			_ = c.Close()
		}
		for i := 0; i < 20 && err != nil; i++ {
			time.Sleep(250 * time.Millisecond)
			lock, err = net.Listen("tcp", lockAddr)
		}
		if err != nil {
			return
		}
	}
	defer lock.Close()
	go func() {
		for {
			c, err := lock.Accept()
			if err != nil {
				return
			}
			buf := make([]byte, 16)
			_ = c.SetReadDeadline(time.Now().Add(2 * time.Second))
			n, _ := c.Read(buf)
			_ = c.Close()
			if strings.HasPrefix(string(buf[:n]), "quit") {
				systray.Quit()
				return
			}
		}
	}()

	logFile, _ := os.OpenFile(filepath.Join(dir, "marketledger.log"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	a := &App{
		dir:      dir,
		logger:   log.New(logFile, "", log.LstdFlags),
		status:   map[string]string{},
		items:    map[string]*systray.MenuItem{},
		syncNow:  make(chan struct{}, 1),
		checkNow: make(chan struct{}, 1),
	}
	a.loadConfig()
	a.log("Market Ledger %s starting", version)
	cleanupUpdateLeftovers()
	systray.Run(a.onReady, func() { a.log("quit") })
}

func (a *App) log(format string, args ...any) { a.logger.Printf(format, args...) }

func (a *App) loadConfig() {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	path := filepath.Join(a.dir, "config.json")
	b, err := os.ReadFile(path)
	if err == nil {
		if err := json.Unmarshal(b, &a.cfg); err != nil {
			// Keep the unreadable file for a look later rather than quietly starting over.
			a.log("config.json is unreadable (%v); moving it to config.json.bad and starting fresh", err)
			if rerr := os.Rename(path, path+".bad"); rerr != nil {
				a.log("moving config.json aside: %v", rerr)
			}
			a.cfg = Config{}
		}
	}
	if a.cfg.Server == "" || a.cfg.Server == oldDefaultServer {
		a.cfg.Server = defaultServer
	}
	if s := os.Getenv("MARKETLEDGER_SERVER"); s != "" { // development
		a.cfg.Server = s
	}
	if a.cfg.Uploaded == nil {
		a.cfg.Uploaded = map[string]string{}
	}
}

// saveConfig writes the settings to disk. It snapshots cfg under cfgMu, so callers must not
// hold cfgMu.
func (a *App) saveConfig() error {
	a.saveMu.Lock()
	defer a.saveMu.Unlock()
	a.cfgMu.Lock()
	b, err := json.MarshalIndent(a.cfg, "", "  ")
	a.cfgMu.Unlock()
	if err != nil {
		return err
	}
	return writeAtomic(filepath.Join(a.dir, "config.json"), b)
}

// --- settings accessors (all take cfgMu) ---------------------------------------------------------

func (a *App) server() string {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	return a.cfg.Server
}

func (a *App) installID() string {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	return a.cfg.InstallID
}

func (a *App) credentials() (id, secret string) {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	return a.cfg.InstallID, a.cfg.Secret
}

func (a *App) savedRoots() []string {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	return append([]string(nil), a.cfg.Roots...)
}

func (a *App) noLogin() bool {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	return a.cfg.NoLogin
}

func (a *App) feedETag() string {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	return a.cfg.FeedETag
}

func (a *App) feedSHA() string {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	return a.cfg.FeedSHA
}

func (a *App) uploadedHash(path string) string {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	return a.cfg.Uploaded[path]
}

// changeConfig applies fn to the settings under cfgMu and saves them.
func (a *App) changeConfig(fn func(c *Config)) error {
	a.cfgMu.Lock()
	fn(&a.cfg)
	a.cfgMu.Unlock()
	return a.saveConfig()
}

// toggleNoLogin flips "start at login" off/on, saves, and returns the new NoLogin value.
func (a *App) toggleNoLogin() bool {
	var v bool
	_ = a.changeConfig(func(c *Config) {
		c.NoLogin = !c.NoLogin
		v = c.NoLogin
	})
	return v
}

// addRoot remembers a WoW folder the user picked; it reports false if it was already saved.
func (a *App) addRoot(dir string) bool {
	added := false
	_ = a.changeConfig(func(c *Config) {
		for _, r := range c.Roots {
			if filepath.Clean(r) == filepath.Clean(dir) {
				return
			}
		}
		c.Roots = append(c.Roots, dir)
		added = true
	})
	return added
}

func (a *App) roots() []string {
	var r []string
	if env := os.Getenv("MARKETLEDGER_WOW_ROOTS"); env != "" { // development: only these
		for _, p := range filepath.SplitList(env) {
			if isForeverRoot(p) {
				r = append(r, p)
			}
		}
	} else {
		r = discoverRoots(a.savedRoots())
	}
	a.mu.Lock()
	a.lastRoot = r
	a.mu.Unlock()
	return r
}

// --- the menu ------------------------------------------------------------------------------------

func (a *App) onReady() {
	if runtime.GOOS == "windows" {
		systray.SetIcon(iconICO)
	} else {
		systray.SetIcon(iconPNG)
	}
	systray.SetTooltip("Market Ledger")

	for _, key := range []string{"wow", "addon", "upload", "feed"} {
		it := systray.AddMenuItem("…", "")
		it.Disable()
		a.items[key] = it
	}
	systray.AddSeparator()
	a.update = systray.AddMenuItem("Checking for updates…", "Download and install a newer Market Ledger app")
	a.update.Disable()
	syncItem := systray.AddMenuItem("Sync now", "Upload new scans and download the latest prices")
	siteItem := systray.AddMenuItem("Open the Market Ledger website", "")
	mineItem := systray.AddMenuItem("See my uploads", "Check that your scans reached the website")
	folderItem := systray.AddMenuItem("Choose WoW folder…", "If it didn't find World of Warcraft by itself")
	loginItem := systray.AddMenuItemCheckbox("Start at login", "", !a.noLogin())
	logItem := systray.AddMenuItem("Show log", "")
	a.addPreviewItem() // "Show what's sent…" (preview.go)
	systray.AddSeparator()
	about := systray.AddMenuItem("Market Ledger "+version, "")
	about.Disable()
	quitItem := systray.AddMenuItem("Quit", "")

	if err := setStartAtLogin(!a.noLogin()); err != nil {
		a.log("start at login: %v", err)
	}

	go func() {
		for {
			select {
			case <-a.update.ClickedCh:
				go a.updateNow()
			case <-syncItem.ClickedCh:
				a.kick()
			case <-siteItem.ClickedCh:
				openURL(a.server())
			case <-mineItem.ClickedCh:
				openURL(a.server() + "/#/activity?source=install:" + a.installID())
			case <-folderItem.ClickedCh:
				a.chooseFolder()
			case <-loginItem.ClickedCh:
				noLogin := a.toggleNoLogin()
				if noLogin {
					loginItem.Uncheck()
				} else {
					loginItem.Check()
				}
				if err := setStartAtLogin(!noLogin); err != nil {
					a.log("start at login: %v", err)
				}
			case <-logItem.ClickedCh:
				openURL("file://" + filepath.Join(a.dir, "marketledger.log"))
			case <-quitItem.ClickedCh:
				systray.Quit()
				return
			}
		}
	}()
	go a.loop()
	go a.appUpdateLoop()
}

func (a *App) setStatus(key, text string) {
	a.mu.Lock()
	a.status[key] = text
	it := a.items[key]
	a.mu.Unlock()
	if it != nil {
		it.SetTitle(text)
	}
}

// kick is "Sync now": sync straight away, retrying anything that failed (unless the server asked
// us to wait), and check for a newer app.
func (a *App) kick() {
	a.retry.retryNow()
	select {
	case a.syncNow <- struct{}{}:
	default:
	}
	select {
	case a.checkNow <- struct{}{}:
	default:
	}
}

func (a *App) chooseFolder() {
	start := "/Applications"
	if runtime.GOOS == "windows" {
		start = `C:\Program Files (x86)`
	}
	dir, err := zenity.SelectFile(zenity.Title("Choose your World of Warcraft folder"), zenity.Directory(), zenity.Filename(start))
	if err != nil || dir == "" {
		return
	}
	// Accept the WoW folder itself, or its _forever_ folder.
	if filepath.Base(dir) == flavor {
		dir = filepath.Dir(dir)
	}
	if !isForeverRoot(dir) {
		_ = zenity.Error("That folder doesn't contain WoW Forever (no _forever_ folder inside). Pick the \"World of Warcraft\" folder.",
			zenity.Title("Market Ledger"))
		return
	}
	a.addRoot(dir) // already saved: still worth a sync, the user is expecting one
	a.kick()
}

// --- the background loop -------------------------------------------------------------------------

func (a *App) loop() {
	lastFeed, lastAddon := time.Time{}, time.Time{}
	tick := time.NewTicker(30 * time.Second)
	defer tick.Stop()
	for {
		roots := a.roots()
		if len(roots) == 0 {
			a.setStatus("wow", "WoW Forever not found: use \"Choose WoW folder…\"")
		} else {
			a.setStatus("wow", fmt.Sprintf("WoW Forever: %s", roots[0]))
			if err := a.register(); err != nil {
				a.setStatus("upload", "Can't reach the server: "+err.Error())
			} else {
				if time.Since(lastAddon) > 6*time.Hour {
					a.ensureAddon()
					lastAddon = time.Now()
				}
				a.uploadChanged()
				if time.Since(lastFeed) > 10*time.Minute {
					a.refreshFeed()
					lastFeed = time.Now()
				}
			}
		}
		select {
		case <-tick.C:
		case <-a.syncNow:
			lastFeed, lastAddon = time.Time{}, time.Time{}
		}
	}
}

// How often the app looks for a newer version of itself. This runs whether or not WoW is found or
// the server took our registration: a newer app may be what fixes either.
const (
	appUpdateFirstCheck = 15 * time.Second
	appUpdateEvery      = 6 * time.Hour
)

func (a *App) appUpdateLoop() {
	t := time.NewTimer(appUpdateFirstCheck)
	defer t.Stop()
	for {
		select {
		case <-t.C:
		case <-a.checkNow:
		}
		a.checkAppUpdate()
		t.Reset(appUpdateEvery) // (Go 1.23+ timers: Reset drops a tick we didn't receive)
	}
}

func openURL(u string) {
	var cmd *exec.Cmd
	switch runtime.GOOS {
	case "darwin":
		cmd = exec.Command("open", u)
	case "windows":
		cmd = exec.Command("rundll32", "url.dll,FileProtocolHandler", u)
	default:
		cmd = exec.Command("xdg-open", u)
	}
	_ = cmd.Start()
}

// Show "Update available" when the server has a newer build of this app for this platform.
func (a *App) checkAppUpdate() {
	r, err := a.availableUpdate()
	switch {
	case updateRefused(err):
		// A newer build that isn't properly signed: never offer it (availableUpdate logged why).
		a.update.SetTitle("Up to date (" + version + ")")
		a.update.Disable()
	case err != nil:
		return // can't tell (offline, server trouble): leave the menu as it was
	case r != nil:
		a.update.SetTitle("Update to " + r.Version + " now")
		a.update.Enable()
		if os.Getenv("MARKETLEDGER_TEST_UPDATE") == "1" { // development: exercise the updater
			go a.updateNow()
		}
	default:
		a.update.SetTitle("Up to date (" + version + ")")
		a.update.Disable()
	}
}

// newer reports whether dotted version x is greater than y ("0.10.0" > "0.9.2").
func newer(x, y string) bool {
	px, py := strings.Split(x, "."), strings.Split(y, ".")
	for i := 0; i < len(px) || i < len(py); i++ {
		var a, b int
		if i < len(px) {
			a, _ = strconv.Atoi(px[i])
		}
		if i < len(py) {
			b, _ = strconv.Atoi(py[i])
		}
		if a != b {
			return a > b
		}
	}
	return false
}
