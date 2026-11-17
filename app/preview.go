package main

// "Show what's sent…": save the exact upload bodies to a folder and open it, without uploading.

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"fyne.io/systray"
	"github.com/ncruces/zenity"
)

// previewFolder is the folder (in the app's settings folder) "Show what's sent…" fills.
const previewFolder = "What is sent"

// addPreviewItem adds "Show what's sent…" to the menu and handles its clicks.
func (a *App) addPreviewItem() {
	it := systray.AddMenuItem("Show what's sent…",
		"Save the exact files the app uploads to a folder and open it. Nothing is uploaded.")
	go func() {
		for range it.ClickedCh {
			dir, err := a.writePreview(time.Now())
			if err != nil {
				a.log("show what's sent: %v", err)
				_ = zenity.Error("Couldn't save the files: "+err.Error(), zenity.Title("Market Ledger"))
				continue
			}
			openFolder(dir)
		}
	}()
}

// writePreview writes, for every WoW account it finds, the body each upload of Auctionator.lua and
// MarketLedger.lua sends (through uploadBody, the same code the uploads use) into a fresh
// previewFolder, with a README.txt saying where each would go and whether it's due. It sends
// nothing and changes no upload state. It returns the folder.
func (a *App) writePreview(now time.Time) (string, error) {
	out := filepath.Join(a.dir, previewFolder)
	if err := os.RemoveAll(out); err != nil { // only ever holds what an earlier preview wrote
		return "", err
	}
	if err := os.MkdirAll(out, 0o700); err != nil {
		return "", err
	}
	var readme strings.Builder
	fmt.Fprintf(&readme, "What Market Ledger %s uploads, saved %s. Nothing was uploaded to make these.\r\n\r\n", version, now.Format("Jan 2 2006 15:04"))
	fmt.Fprintf(&readme, "Each file here is byte for byte the body the app sends for that file: an HTTP POST to\r\n"+
		"%s/api/upload/<kind>, with the headers\r\n"+
		"  Authorization: Install <this install's ID>.<its secret>\r\n"+
		"  Content-Type: application/octet-stream\r\n"+
		"  X-MarketLedger-Version: %s\r\n"+
		"From Auctionator.lua only the price database, vendor price cache and scan times are kept (strip.go).\r\n"+
		"MarketLedger.lua is sent as it is. Files are uploaded when they change.\r\n\r\n", a.server(), version)

	roots := a.roots()
	if len(roots) == 0 {
		readme.WriteString("WoW Forever wasn't found, so there's nothing to send. Use \"Choose WoW folder…\".\r\n")
	}
	n := 0
	for ri, root := range roots {
		for _, sv := range savedVariablesDirs(root) {
			account := filepath.Base(filepath.Dir(sv))
			prefix := account
			if len(roots) > 1 {
				prefix = fmt.Sprintf("%d %s", ri+1, account)
			}
			for _, f := range uploadFiles {
				path := filepath.Join(sv, f.name)
				if _, err := os.Stat(path); err != nil {
					continue
				}
				fmt.Fprintf(&readme, "%s\r\n", path)
				data, h, err := uploadBody(path, f.kind)
				switch {
				case err != nil:
					fmt.Fprintf(&readme, "  can't read it: %v\r\n\r\n", err)
					continue
				case h == "":
					readme.WriteString("  nothing to send from it yet\r\n\r\n")
					continue
				}
				name := prefix + " - " + f.name
				if err := os.WriteFile(filepath.Join(out, name), data, 0o600); err != nil {
					return "", err
				}
				n++
				state := "will be sent at the next sync (changed since its last upload)"
				switch {
				case a.uploadedHash(path) == h:
					state = "already sent: not sent again until it changes"
				case a.retry.isRejected(path, h):
					state = "the server turned this version away: not sent again until it changes"
				}
				fmt.Fprintf(&readme, "  -> %s\r\n  POST /api/upload/%s, %d bytes, sha256 %s\r\n  %s\r\n\r\n", name, f.kind, len(data), h, state)
			}
		}
	}
	if len(roots) > 0 && n == 0 {
		readme.WriteString("No saved files with anything to send yet: log out or /reload in WoW after a scan.\r\n")
	}
	if err := os.WriteFile(filepath.Join(out, "README.txt"), []byte(readme.String()), 0o600); err != nil {
		return "", err
	}
	a.log("show what's sent: wrote %d file(s) to %s", n, out)
	return out, nil
}

// openFolder shows a folder in Finder or Explorer.
func openFolder(dir string) {
	var cmd *exec.Cmd
	switch runtime.GOOS {
	case "darwin":
		cmd = exec.Command("open", dir)
	case "windows":
		cmd = exec.Command("explorer", dir)
	default:
		cmd = exec.Command("xdg-open", dir)
	}
	_ = cmd.Start()
}
