package main

// Talking to the Market Ledger server: registering this install, uploading scans, keeping the
// addon installed and up to date, and writing the merged price feed into it.

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"time"
)

var client = &http.Client{Timeout: 5 * time.Minute}

// register gets this install an ID and secret from the server, once. Failures back off (the
// server rate-limits registrations), so it may return an error without trying.
func (a *App) register() error {
	if a.installID() != "" {
		return nil
	}
	if err := a.retry.registerBlocked(time.Now()); err != nil {
		return err
	}
	if err := a.registerOnce(); err != nil {
		at := a.retry.registerFailed(time.Now(), err)
		a.log("registering failed: %v (trying again at %s)", err, at.Format("15:04:05"))
		return err
	}
	a.retry.registerSucceeded()
	return nil
}

func (a *App) registerOnce() error {
	body, _ := json.Marshal(map[string]string{"platform": runtime.GOOS + "/" + runtime.GOARCH, "version": version})
	resp, err := client.Post(a.server()+"/api/installs", "application/json", bytes.NewReader(body))
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		e := newHTTPError(resp, time.Now())
		e.msg = "registering: " + e.msg
		return e
	}
	var v struct{ ID, Secret string }
	if err := json.NewDecoder(resp.Body).Decode(&v); err != nil {
		return err
	}
	err = a.changeConfig(func(c *Config) { c.InstallID, c.Secret = v.ID, v.Secret })
	a.log("registered as install %s", v.ID)
	return err
}

// --- uploads -------------------------------------------------------------------------------------

var uploadFiles = []struct{ kind, name string }{
	{"auctionator", "Auctionator.lua"},
	{"marketledger", "MarketLedger.lua"},
}

// Upload any saved-variables file that changed since its last upload. WoW writes these when you
// log out or /reload; a file written in the last few seconds is left for the next pass. A failed
// upload waits longer each time before it's retried; content the server turned away isn't sent
// again until the file changes.
func (a *App) uploadChanged() {
	a.mu.Lock()
	empty := a.status["upload"] == ""
	a.mu.Unlock()
	if empty {
		if line := a.lastUploadLine(); line != "" {
			a.setStatus("upload", line)
		} else {
			a.setStatus("upload", "Waiting for WoW to save a scan (log out or /reload)")
		}
	}
	for _, root := range a.roots() {
		for _, dir := range savedVariablesDirs(root) {
			for _, f := range uploadFiles {
				path := filepath.Join(dir, f.name)
				st, err := os.Stat(path)
				if err != nil || time.Since(st.ModTime()) < 5*time.Second {
					continue
				}
				// An unchanged file has the hash it had last time: no need to read it again.
				h, known := a.retry.cachedHash(path, st)
				var data []byte
				if !known {
					if data, h, err = a.readUpload(path, f.kind, st); err != nil {
						a.setStatus("upload", "Can't read "+f.name+": "+err.Error())
						continue
					}
				}
				if h == "" || a.uploadedHash(path) == h || a.retry.isRejected(path, h) {
					continue // nothing in it yet, already sent, or turned away
				}
				if !a.retry.uploadReady(path, time.Now()) {
					continue // waiting after a failure
				}
				if data == nil {
					if data, h, err = a.readUpload(path, f.kind, st); err != nil {
						a.setStatus("upload", "Can't read "+f.name+": "+err.Error())
						continue
					}
					if h == "" {
						continue
					}
				}
				reply, err := a.upload(f.kind, data)
				if err != nil {
					o, isOutcome := failedOutcome(err, time.Now())
					if rejection(err) {
						a.retry.reject(path, h)
						a.log("upload %s turned away: %v (not sending it again until it changes)", path, err)
						if isOutcome {
							a.recordOutcome(f.kind, o) // malformed, or a refused version with its reason
						} else {
							a.setStatus("upload", "The server turned away "+f.name+": "+err.Error())
						}
						continue
					}
					at := a.retry.uploadFailed(path, time.Now(), err)
					a.log("upload %s failed: %v (trying again at %s)", path, err, at.Format("15:04:05"))
					if isOutcome {
						a.recordOutcome(f.kind, o) // busy
					} else {
						a.setStatus("upload", "Upload failed: "+err.Error())
					}
					continue
				}
				a.retry.uploadSucceeded(path)
				_ = a.changeConfig(func(c *Config) {
					if c.Uploaded == nil {
						c.Uploaded = map[string]string{}
					}
					c.Uploaded[path] = h
				})
				a.log("uploaded %s: %s", path, reply.Message)
				a.recordOutcome(f.kind, UploadOutcome{At: time.Now(), Outcome: reply.Outcome, Message: reply.Message})
			}
		}
	}
}

// readUpload reads a saved-variables file, keeps what's uploaded from it, and returns that and its
// hash ("" when there's nothing to upload yet). It remembers the hash against the file's stat.
func (a *App) readUpload(path, kind string, st os.FileInfo) ([]byte, string, error) {
	data, h, err := uploadBody(path, kind)
	if err != nil {
		return nil, "", err
	}
	a.retry.remember(path, st, h)
	return data, h, nil
}

// uploadBody reads a saved-variables file and returns exactly the body an upload of it sends, and
// that body's sha256 ("" when there's nothing to send yet). "Show what's sent" uses it too, so
// what it saves is byte for byte what's uploaded.
func uploadBody(path, kind string) ([]byte, string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, "", err
	}
	if kind == "auctionator" {
		data = keepTopLevel(data, auctionatorKeep)
	}
	h := ""
	if len(data) > 0 { // an Auctionator file with no price data in it yet has nothing to send
		sum := sha256.Sum256(data)
		h = hex.EncodeToString(sum[:])
	}
	return data, h, nil
}

// upload sends one file and returns what the server said happened to it.
func (a *App) upload(kind string, data []byte) (uploadReply, error) {
	id, secret := a.credentials()
	req, _ := http.NewRequest("POST", a.server()+"/api/upload/"+kind, bytes.NewReader(data))
	req.Header.Set("Authorization", "Install "+id+"."+secret)
	req.Header.Set("Content-Type", "application/octet-stream")
	req.Header.Set("X-MarketLedger-Version", version)
	resp, err := client.Do(req)
	if err != nil {
		return uploadReply{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == 401 {
		// Our registration is gone: start over with a new one next time.
		// Only forget the registration we sent: a fresh one may have replaced it meanwhile.
		_ = a.changeConfig(func(c *Config) {
			if c.InstallID == id && c.Secret == secret {
				c.InstallID, c.Secret = "", ""
			}
		})
		return uploadReply{}, &httpError{status: 401, msg: "the server didn't accept this install"}
	}
	if resp.StatusCode != 200 {
		return uploadReply{}, newHTTPError(resp, time.Now())
	}
	return readUploadReply(resp), nil
}

// --- the addon -----------------------------------------------------------------------------------

var tocVersion = regexp.MustCompile(`(?m)^## Version:\s*(\S+)`)

func installedAddonVersion(root string) string {
	b, err := os.ReadFile(filepath.Join(addonsDir(root), "MarketLedger", "MarketLedger.toc"))
	if err != nil {
		return ""
	}
	if m := tocVersion.FindSubmatch(b); m != nil {
		return string(m[1])
	}
	return "?"
}

// Install or update the Market Ledger addon in every WoW folder. A folder that's a symlink (a
// developer's checkout) is left alone.
func (a *App) ensureAddon() {
	resp, err := client.Get(a.server() + "/downloads/version.json")
	if err != nil {
		a.log("version check: %v", err)
		return
	}
	var v struct{ Version, Sha256 string } // no sha256 from servers before it was published
	_ = json.NewDecoder(resp.Body).Decode(&v)
	resp.Body.Close()
	if v.Version == "" {
		return
	}
	for _, root := range a.roots() {
		dest := filepath.Join(addonsDir(root), "MarketLedger")
		if fi, err := os.Lstat(dest); err == nil && fi.Mode()&os.ModeSymlink != 0 {
			a.setStatus("addon", "Market Ledger addon: developer copy")
			continue
		}
		have := installedAddonVersion(root)
		if have == v.Version {
			a.setStatus("addon", "Market Ledger addon "+have)
			continue
		}
		if err := a.installAddon(root, v.Sha256); err != nil {
			a.log("installing addon in %s: %v", root, err)
			a.setStatus("addon", "Couldn't install the addon: "+err.Error())
			continue
		}
		a.log("installed addon %s in %s (had %q)", v.Version, root, have)
		a.setStatus("addon", "Market Ledger addon "+v.Version+" installed: restart WoW to load it")
		a.cfgMu.Lock()
		a.cfg.FeedETag = "" // write the feed into the fresh copy (saved with the next feed)
		a.cfgMu.Unlock()
	}
}

// installAddon downloads the addon and unpacks it into root. With a sha256 (from version.json)
// the download must match it.
func (a *App) installAddon(root, sha string) error {
	resp, err := client.Get(a.server() + "/downloads/MarketLedger.zip")
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return errors.New(resp.Status)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 20<<20))
	if err != nil {
		return err
	}
	if sha != "" {
		if sum := sha256.Sum256(data); !strings.EqualFold(hex.EncodeToString(sum[:]), sha) {
			return errors.New("the addon download didn't match its published checksum")
		}
	}
	zr, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return err
	}
	addons := addonsDir(root)
	if err := os.MkdirAll(addons, 0o755); err != nil {
		return err
	}
	// Unpack beside the old copy, then swap, so WoW never sees half an addon.
	tmp, err := os.MkdirTemp(addons, ".MarketLedger-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	for _, f := range zr.File {
		name := filepath.Clean(f.Name)
		if !strings.HasPrefix(name, "MarketLedger") || strings.Contains(name, "..") {
			continue
		}
		target := filepath.Join(tmp, name)
		if f.FileInfo().IsDir() {
			_ = os.MkdirAll(target, 0o755)
			continue
		}
		_ = os.MkdirAll(filepath.Dir(target), 0o755)
		rc, err := f.Open()
		if err != nil {
			return err
		}
		b, err := io.ReadAll(io.LimitReader(rc, 20<<20))
		rc.Close()
		if err != nil {
			return err
		}
		if err := os.WriteFile(target, b, 0o644); err != nil {
			return err
		}
	}
	dest := filepath.Join(addons, "MarketLedger")
	old := dest + ".old"
	_ = os.RemoveAll(old)
	if _, err := os.Stat(dest); err == nil {
		if err := os.Rename(dest, old); err != nil {
			return err
		}
	}
	if err := os.Rename(filepath.Join(tmp, "MarketLedger"), dest); err != nil {
		_ = os.Rename(old, dest)
		return err
	}
	_ = os.RemoveAll(old)
	return nil
}

// --- the price feed ------------------------------------------------------------------------------

// Download the merged prices and write them into the addon's Data/Feed.lua. WoW reads it the next
// time you log in or /reload. The download is skipped (304) only while every copy on disk is the
// one we last wrote: an addon manager that replaces the MarketLedger folder takes the feed with
// it, and the next check puts it back.
func (a *App) refreshFeed() {
	req, _ := http.NewRequest("GET", a.server()+"/api/feed.lua", nil)
	if etag := a.feedETag(); etag != "" && a.feedOnDiskOK() {
		req.Header.Set("If-None-Match", etag)
	}
	resp, err := client.Do(req)
	if err != nil {
		a.setStatus("feed", "Can't reach the server: "+err.Error())
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode == 304 {
		a.setStatus("feed", "Guild prices up to date ("+time.Now().Format("15:04")+")")
		return
	}
	if resp.StatusCode != 200 {
		a.setStatus("feed", "Price download failed: "+resp.Status)
		return
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, int64(maxFeed)+1))
	if err == nil && len(body) > maxFeed {
		err = fmt.Errorf("the feed is larger than %d bytes", maxFeed)
	}
	if err != nil || !bytes.Contains(body, []byte("MARKETLEDGER_FEED")) {
		if err != nil {
			a.log("price download: %v", err)
		}
		a.setStatus("feed", "Price download was incomplete")
		return
	}
	wrote, failed := 0, 0
	for _, root := range a.roots() {
		dir := filepath.Join(addonsDir(root), "MarketLedger")
		if _, err := os.Stat(dir); err != nil {
			continue
		}
		if err := writeAtomic(filepath.Join(dir, "Data", "Feed.lua"), body); err != nil {
			a.log("writing feed in %s: %v", root, err)
			failed++
			continue
		}
		wrote++
	}
	switch {
	case failed > 0:
		// Keep the old ETag, so the next check downloads the feed again for the folder that missed it.
		a.setStatus("feed", fmt.Sprintf("Couldn't write guild prices into %d WoW folder(s): see the log", failed))
	case wrote > 0:
		etag, sum := resp.Header.Get("ETag"), sha256.Sum256(body)
		_ = a.changeConfig(func(c *Config) { c.FeedETag, c.FeedSHA = etag, hex.EncodeToString(sum[:]) })
		a.setStatus("feed", "Guild prices updated "+time.Now().Format("Jan 2 15:04")+" (/reload in game)")
	}
}

// feedOnDiskOK reports whether every installed MarketLedger addon's Data/Feed.lua is the feed this
// app last wrote (by its sha256). A missing or different file means something replaced it.
func (a *App) feedOnDiskOK() bool {
	want := a.feedSHA()
	if want == "" {
		return false // written before the app kept a hash: write it once more to learn it
	}
	for _, root := range a.roots() {
		dir := filepath.Join(addonsDir(root), "MarketLedger")
		if _, err := os.Stat(dir); err != nil {
			continue // no addon here: nothing to write into
		}
		f, err := os.Open(filepath.Join(dir, "Data", "Feed.lua"))
		if err != nil {
			return false
		}
		h := sha256.New()
		_, err = io.Copy(h, io.LimitReader(f, int64(maxFeed)+1))
		f.Close()
		if err != nil || hex.EncodeToString(h.Sum(nil)) != want {
			return false
		}
	}
	return true
}

// maxFeed is the largest price feed the app accepts; a bigger one is treated as a failed download.
var maxFeed = 50 << 20 // (a variable so tests can lower it)

func writeAtomic(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	// A unique temp file beside the target, so concurrent writers never share one, flushed to
	// disk before the rename so a crash leaves either the old file or the new one.
	f, err := os.CreateTemp(filepath.Dir(path), "."+filepath.Base(path)+".*.tmp")
	if err != nil {
		return err
	}
	tmp := f.Name()
	ok := false
	defer func() {
		if !ok {
			_ = os.Remove(tmp)
		}
	}()
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Chmod(tmp, 0o644); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		return err
	}
	ok = true
	return nil
}
