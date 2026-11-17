package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"fyne.io/systray"
)

const launchLabel = "fyi.inevitable.marketledger"

func maybeSelfInstall() bool { return false } // Mac: the app is dragged into Applications

// A LaunchAgent that opens the app at login. Points at the .app bundle we're running from.
func setStartAtLogin(on bool) error {
	home, _ := os.UserHomeDir()
	plist := filepath.Join(home, "Library", "LaunchAgents", launchLabel+".plist")
	if !on {
		err := os.Remove(plist)
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	exe, _ = filepath.EvalSymlinks(exe)
	bundle := exe
	if i := strings.Index(exe, ".app/"); i >= 0 {
		bundle = exe[:i+4]
	} else {
		return nil // not running from an .app (development): don't register
	}
	body := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>%s</string>
  <key>ProgramArguments</key>
  <array><string>/usr/bin/open</string><string>-g</string><string>%s</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
`, launchLabel, xmlEscape(bundle))
	if err := os.MkdirAll(filepath.Dir(plist), 0o755); err != nil {
		return err
	}
	if old, err := os.ReadFile(plist); err == nil && string(old) == body {
		return nil
	}
	if err := os.WriteFile(plist, []byte(body), 0o644); err != nil {
		return err
	}
	_ = exec.Command("launchctl", "bootstrap", fmt.Sprintf("gui/%d", os.Getuid()), plist).Run()
	return nil
}

func xmlEscape(s string) string {
	return strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;").Replace(s)
}

// codeRequirement is what a new bundle's code signature must satisfy before it replaces this one:
// our bundle id, signed with a Developer ID certificate issued to our team (HNDPMQPF22). It's the
// designated requirement codesign gives release builds.
const codeRequirement = `identifier "fyi.inevitable.marketledger" and anchor apple generic and ` +
	`certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and ` +
	`certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and ` +
	`certificate leaf[subject.OU] = "HNDPMQPF22"`

// verifyBundle checks a bundle's code signature (every nested file, strictly) against
// codeRequirement.
func verifyBundle(app string) error {
	out, err := exec.Command("codesign", "--verify", "--deep", "--strict", "-R="+codeRequirement, app).CombinedOutput()
	if err != nil {
		return fmt.Errorf("the new app's code signature didn't check out: %v %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

// relaunchScript waits for this copy to quit, opens the new bundle ($1), and waits for it to start:
// the new copy removes the scratch folder ($2) as it starts (cleanupBundleLeftovers). If that
// hasn't happened within two minutes, the new version is put aside and the previous one, kept in
// the scratch folder until now, is put back and opened.
const relaunchScript = `sleep 2
/usr/bin/open "$1"
i=0
while [ -d "$2" ] && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done
if [ -d "$2/previous.app" ]; then
  rm -rf "$2/failed.app"
  mv "$1" "$2/failed.app" && mv "$2/previous.app" "$1" && /usr/bin/open "$1"
fi`

// installUpdate replaces the running .app bundle with the one in the downloaded zip, then reopens
// it and quits. The zip is notarized; it isn't quarantined, since the app (not a browser) fetched
// it. The bundle's code signature is checked before anything is swapped, and the previous bundle
// is kept until the new one has started.
func installUpdate(zipPath string) error {
	defer os.Remove(zipPath)
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	exe, _ = filepath.EvalSymlinks(exe)
	i := strings.Index(exe, ".app/")
	if i < 0 {
		return fmt.Errorf("not running from an .app bundle")
	}
	bundle := exe[:i+4]
	tmp, err := os.MkdirTemp(filepath.Dir(bundle), ".MarketLedger-update-")
	if err != nil {
		return fmt.Errorf("can't write next to %s: %w", bundle, err)
	}
	swapped := false
	defer func() {
		if !swapped {
			_ = os.RemoveAll(tmp)
		}
	}()
	if out, err := exec.Command("ditto", "-x", "-k", zipPath, tmp).CombinedOutput(); err != nil {
		return fmt.Errorf("unzipping: %v %s", err, out)
	}
	fresh := filepath.Join(tmp, "Market Ledger.app")
	if _, err := os.Stat(fresh); err != nil {
		return fmt.Errorf("the download had no Market Ledger.app")
	}
	if err := verifyBundle(fresh); err != nil {
		return err
	}
	old := filepath.Join(tmp, "previous.app")
	if err := os.Rename(bundle, old); err != nil {
		return err
	}
	if err := os.Rename(fresh, bundle); err != nil {
		_ = os.Rename(old, bundle)
		return err
	}
	// From here tmp holds previous.app: the new copy removes it once it has started, or the
	// relaunch script puts it back if the new copy doesn't start.
	swapped = true
	_ = os.Remove(zipPath) // quitting ends the process before deferred calls would run
	// Reopen once we've quit (the new copy would otherwise find us still holding the lock).
	if err := exec.Command("/bin/sh", "-c", relaunchScript, "sh", bundle, tmp).Start(); err != nil {
		// Can't relaunch: put the old bundle back and carry on running it.
		_ = os.Rename(bundle, filepath.Join(tmp, "failed.app"))
		_ = os.Rename(old, bundle)
		swapped = false
		return fmt.Errorf("starting the new version: %w", err)
	}
	systray.Quit()
	return nil
}

// cleanupBundleLeftovers removes the scratch folders updates leave beside the app: the previous
// version, kept until this one started (removing it is also how the relaunch script knows this
// copy started), or what an interrupted update left.
func cleanupBundleLeftovers() {
	exe, err := os.Executable()
	if err != nil {
		return
	}
	exe, _ = filepath.EvalSymlinks(exe)
	if i := strings.Index(exe, ".app/"); i >= 0 {
		old, _ := filepath.Glob(filepath.Join(filepath.Dir(exe[:i+4]), ".MarketLedger-update-*"))
		for _, d := range old {
			_ = os.RemoveAll(d)
		}
	}
}
