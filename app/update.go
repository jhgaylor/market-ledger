package main

// Updating the app in place: check the release's signature, download the new build, check it
// against the signed checksum, install it, and restart. Windows runs the installer silently (it
// asks this copy to quit, installs, and starts the new one); Mac checks the bundle's code
// signature, swaps the .app bundle and reopens it.
//
// The server isn't trusted with what gets installed: each release is signed on the release
// machine (app/release.sh, with cmd/release-key) and the app checks that signature against the
// public key below before downloading anything. A compromised server or admin token can withhold
// updates, but can't make installed apps run something else.

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"marketledger/internal/relsig"
)

// releasePublicKey verifies release signatures (base64 Ed25519). Its private half is
// ~/.config/marketledger/release-signing.key on the release machine.
const releasePublicKey = "li1GRXvc5x60++3YAE8+giQ2r5nHbkqIhdm7ajhBeEI="

// releaseKey is the key releases are checked against (a variable so tests can use their own).
var releaseKey = func() ed25519.PublicKey {
	k, err := relsig.ParsePublicKey(releasePublicKey)
	if err != nil {
		panic(err)
	}
	return k
}()

type release struct {
	Name      string `json:"name"`
	Version   string `json:"version"`
	Sha256    string `json:"sha256"`
	Signature string `json:"signature"`
}

func releaseName() string {
	if runtime.GOOS == "windows" {
		return "MarketLedger-Setup.exe"
	}
	return "MarketLedger-mac.zip"
}

// latestRelease returns the server's newest build for this platform (not yet verified).
func (a *App) latestRelease() (*release, error) {
	resp, err := client.Get(a.server() + "/downloads/app/releases.json")
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, errors.New("releases.json: " + resp.Status)
	}
	var rels []release
	if err := json.NewDecoder(resp.Body).Decode(&rels); err != nil {
		return nil, err
	}
	for _, r := range rels {
		if r.Name == releaseName() {
			return &r, nil
		}
	}
	return nil, errors.New("no build for this platform")
}

// verifyRelease checks that r is a signed build of this platform's app (name) and newer than the
// running version. Nothing is downloaded until this passes.
func verifyRelease(r *release, name, running string, pub ed25519.PublicKey) error {
	if r.Name != name {
		return fmt.Errorf("release is %q, not %q", r.Name, name)
	}
	if !newer(r.Version, running) {
		return fmt.Errorf("release %s isn't newer than %s", r.Version, running)
	}
	if b, err := hex.DecodeString(r.Sha256); err != nil || len(b) != sha256.Size {
		return errors.New("release has no valid sha256")
	}
	return relsig.Verify(pub, r.Name, r.Version, r.Sha256, r.Signature)
}

// errUpdateRefused marks a newer build that failed verification.
var errUpdateRefused = errors.New("update refused")

func updateRefused(err error) bool { return errors.Is(err, errUpdateRefused) }

// availableUpdate returns the server's newest build for this platform when it's newer than this
// one, or nil when there's nothing newer. A newer build that fails verifyRelease is an error (and
// logged): it's never offered.
func (a *App) availableUpdate() (*release, error) {
	r, err := a.latestRelease()
	if err != nil {
		return nil, err
	}
	if version == "dev" || !newer(r.Version, version) {
		return nil, nil
	}
	if err := verifyRelease(r, releaseName(), version, releaseKey); err != nil {
		a.log("refusing update to %s: %v", r.Version, err)
		return nil, fmt.Errorf("%w: %s: %v", errUpdateRefused, r.Version, err)
	}
	return r, nil
}

// download fetches the build to a temp file and checks its sha256 (the one verifyRelease checked
// the signature of).
func (a *App) download(r *release) (string, error) {
	resp, err := client.Get(a.server() + "/downloads/app/" + r.Name)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return "", errors.New(resp.Status)
	}
	f, err := os.CreateTemp("", "MarketLedger-*-"+r.Name)
	if err != nil {
		return "", err
	}
	h := sha256.New()
	_, err = io.Copy(io.MultiWriter(f, h), io.LimitReader(resp.Body, 200<<20))
	f.Close()
	if err != nil {
		os.Remove(f.Name())
		return "", err
	}
	if got := hex.EncodeToString(h.Sum(nil)); !strings.EqualFold(got, r.Sha256) {
		os.Remove(f.Name())
		return "", fmt.Errorf("download didn't match the published checksum")
	}
	return f.Name(), nil
}

// cleanupUpdateLeftovers removes what earlier updates left behind: downloaded builds in the temp
// folder (a running installer can't delete itself) and, on Mac, the previous bundle kept beside
// the app until this (new) version started.
func cleanupUpdateLeftovers() {
	old, _ := filepath.Glob(filepath.Join(os.TempDir(), "MarketLedger-*-MarketLedger-*"))
	for _, f := range old {
		if st, err := os.Stat(f); err == nil && time.Since(st.ModTime()) > time.Hour {
			_ = os.Remove(f)
		}
	}
	cleanupBundleLeftovers()
}

// updateNow installs the newest build and restarts into it.
func (a *App) updateNow() {
	r, err := a.availableUpdate()
	if err == nil && r == nil {
		err = errors.New("no newer version")
	}
	if err != nil {
		a.setStatus("upload", "Update failed: "+err.Error())
		return
	}
	a.update.SetTitle("Updating to " + r.Version + "…")
	a.update.Disable()
	path, err := a.download(r)
	if err == nil {
		a.log("updating to %s from %s", r.Version, filepath.Base(path))
		err = installUpdate(path) // on success the app quits and the new one starts
	}
	if err != nil {
		a.log("update failed: %v", err)
		a.update.SetTitle("Update failed, try again (" + r.Version + ")")
		a.update.Enable()
	}
}
