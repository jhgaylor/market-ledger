package main

// What happened to each upload, as the server said: shown in the menu ("Last upload 10:42: 37 new
// prices") and kept in the settings, so it's still there after a restart.

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"sort"
	"strings"
	"time"
)

// Outcomes the server reports (lib/db/uploads.mjs uploadOutcome, server.mjs).
const (
	outcomeAccepted       = "accepted"
	outcomeNothingNew     = "nothing_new"
	outcomeMalformed      = "malformed"
	outcomeBusy           = "busy"
	outcomeVersionRefused = "version_refused"
)

// UploadOutcome is what happened to the last upload of one kind of file.
type UploadOutcome struct {
	At      time.Time `json:"at"`
	Outcome string    `json:"outcome"`
	Message string    `json:"message"` // the server's words: "37 new prices", or why it was refused
}

// uploadReply is the server's answer to an upload that went through. Servers from before outcomes
// existed send neither field.
type uploadReply struct {
	Outcome   string `json:"outcome"`
	Message   string `json:"message"`
	Duplicate bool   `json:"duplicate"`
}

func readUploadReply(resp *http.Response) uploadReply {
	var r uploadReply
	_ = json.NewDecoder(io.LimitReader(resp.Body, 64<<10)).Decode(&r)
	if r.Outcome == "" {
		r.Outcome, r.Message = outcomeAccepted, "uploaded"
		if r.Duplicate {
			r.Outcome, r.Message = outcomeNothingNew, "nothing new"
		}
	}
	return r
}

// failedOutcome is the outcome of an upload the server answered with an error, or false for a
// failure it didn't answer (offline, a timeout), which isn't an outcome.
func failedOutcome(err error, now time.Time) (UploadOutcome, bool) {
	var he *httpError
	if !errors.As(err, &he) {
		return UploadOutcome{}, false
	}
	switch {
	case versionRefused(err):
		return UploadOutcome{At: now, Outcome: outcomeVersionRefused, Message: he.msg}, true
	case he.status == 503 || he.status == 429:
		return UploadOutcome{At: now, Outcome: outcomeBusy, Message: "server busy, sending it again later"}, true
	case he.status == 400 || he.status == 413:
		return UploadOutcome{At: now, Outcome: outcomeMalformed, Message: "the server couldn't read it, see the log"}, true
	}
	return UploadOutcome{}, false
}

var kindLabel = map[string]string{"auctionator": "Auctionator", "marketledger": "addon"}

// uploadLine is the menu's upload line from the latest outcome of each kind. Uploads in the same
// sync (within two minutes of the newest) are shown together; a refused version is shown alone,
// since it needs doing something about.
func uploadLine(outcomes map[string]UploadOutcome, now time.Time) string {
	kinds := make([]string, 0, len(outcomes))
	for k := range outcomes {
		kinds = append(kinds, k)
	}
	if len(kinds) == 0 {
		return ""
	}
	sort.Slice(kinds, func(i, j int) bool { return outcomes[kinds[i]].At.After(outcomes[kinds[j]].At) })
	newest := outcomes[kinds[0]].At
	var parts []string
	for _, k := range kinds {
		o := outcomes[k]
		if newest.Sub(o.At) > 2*time.Minute {
			continue
		}
		if o.Outcome == outcomeVersionRefused {
			return o.Message
		}
		msg := o.Message
		if len(kinds) > 1 {
			if l := kindLabel[k]; l != "" {
				msg += " (" + l + ")"
			}
		}
		parts = append(parts, msg)
	}
	when := newest.Local().Format("15:04")
	if y, m, d := newest.Local().Date(); y != now.Local().Year() || m != now.Local().Month() || d != now.Local().Day() {
		when = newest.Local().Format("Jan 2 15:04")
	}
	return "Last upload " + when + ": " + strings.Join(parts, ", ")
}

// recordOutcome remembers what happened to an upload of kind and puts it in the menu.
func (a *App) recordOutcome(kind string, o UploadOutcome) {
	var line string
	_ = a.changeConfig(func(c *Config) {
		if c.LastUploads == nil {
			c.LastUploads = map[string]UploadOutcome{}
		}
		c.LastUploads[kind] = o
		line = uploadLine(c.LastUploads, time.Now())
	})
	a.setStatus("upload", line)
}

// lastUploadLine is the upload line from the saved outcomes ("" if there are none yet).
func (a *App) lastUploadLine() string {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	return uploadLine(a.cfg.LastUploads, time.Now())
}
