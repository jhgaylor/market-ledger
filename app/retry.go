package main

// Retrying failed requests without hammering the server: exponential backoff with jitter, the
// server's Retry-After, and remembering files the server turned away so they aren't sent again
// until they change. All of it lives in memory; a restart starts afresh.

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	backoffMin    = 30 * time.Second
	backoffMax    = 30 * time.Minute
	retryAfterMax = 6 * time.Hour // a hostile or broken Retry-After can't park us for longer
)

// jitter spreads retries out so many apps that failed together don't retry together: it returns
// a duration within 25% either side of d. Tests replace it.
var jitter = func(d time.Duration) time.Duration {
	return d*3/4 + rand.N(d/2)
}

// httpError is a response the server answered with something other than success.
type httpError struct {
	status     int
	msg        string
	retryAfter time.Duration // from Retry-After on a 429 or 503
}

func (e *httpError) Error() string { return e.msg }

// newHTTPError describes resp (whose body it reads a little of) for an error message. The server
// answers errors as {"error": "..."}: that sentence is the message, as it's meant for people (for
// example why an app or addon version is refused).
func newHTTPError(resp *http.Response, now time.Time) *httpError {
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 1000))
	msg := resp.Status
	var v struct{ Error string }
	if json.Unmarshal(b, &v) == nil && strings.TrimSpace(v.Error) != "" {
		msg = strings.TrimSpace(v.Error)
	} else if t := strings.TrimSpace(string(b)); t != "" {
		if len(t) > 300 {
			t = t[:300]
		}
		msg += ": " + t
	}
	e := &httpError{status: resp.StatusCode, msg: msg}
	if resp.StatusCode == 429 || resp.StatusCode == 503 {
		e.retryAfter = parseRetryAfter(resp.Header.Get("Retry-After"), now)
	}
	return e
}

// parseRetryAfter reads a Retry-After header: delay-seconds or an HTTP date.
func parseRetryAfter(v string, now time.Time) time.Duration {
	v = strings.TrimSpace(v)
	if v == "" {
		return 0
	}
	var d time.Duration
	if n, err := strconv.ParseInt(v, 10, 64); err == nil {
		if n <= 0 {
			return 0
		}
		if n > int64(retryAfterMax/time.Second) {
			return retryAfterMax
		}
		d = time.Duration(n) * time.Second
	} else if t, err := http.ParseTime(v); err == nil {
		d = t.Sub(now)
	}
	return max(0, min(d, retryAfterMax))
}

// rejection reports whether err is the server refusing this particular request (a 4xx other than
// 401, 408 and 429): sending the same thing again won't help.
func rejection(err error) bool {
	var he *httpError
	if !errors.As(err, &he) {
		return false
	}
	switch he.status {
	case 401, 408, 429:
		return false
	}
	return he.status >= 400 && he.status < 500
}

// versionRefused reports whether err is the server refusing this app or addon version (426, with
// the reason as its message).
func versionRefused(err error) bool {
	var he *httpError
	return errors.As(err, &he) && he.status == http.StatusUpgradeRequired
}

// backoff paces the retries of one kind of request.
type backoff struct {
	fails int
	next  time.Time // no retry before this
	hold  time.Time // nor before this: the server's Retry-After, which "Sync now" doesn't skip
	err   error     // the last failure
}

// failed records a failure at now and returns when the next attempt may go.
func (b *backoff) failed(now time.Time, err error) time.Time {
	b.fails++
	d := backoffMax
	if shift := b.fails - 1; shift < 16 && backoffMin<<shift < backoffMax {
		d = backoffMin << shift
	}
	b.next = now.Add(jitter(d))
	b.err = err
	var he *httpError
	if errors.As(err, &he) && he.retryAfter > 0 {
		b.hold = now.Add(he.retryAfter)
	}
	return b.until()
}

// until is when the next attempt may go.
func (b *backoff) until() time.Time {
	if b.hold.After(b.next) {
		return b.hold
	}
	return b.next
}

func (b *backoff) ready(now time.Time) bool { return !now.Before(b.until()) }

// fileSeen is what a saved-variables file held the last time it was read, so an unchanged file
// isn't read and stripped again on every pass.
type fileSeen struct {
	mod  time.Time
	size int64
	hash string // of what would be uploaded; "" when there's nothing to upload
}

// retryState is the App's memory of failures. Its own lock: "Sync now" resets it from the menu.
type retryState struct {
	mu       sync.Mutex
	register backoff
	uploads  map[string]*backoff // by file path
	rejected map[string]string   // file path -> hash of the content the server turned away
	seen     map[string]fileSeen // by file path
}

// registerBlocked returns an error while registration is waiting to be retried.
func (r *retryState) registerBlocked(now time.Time) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.register.ready(now) {
		return nil
	}
	return fmt.Errorf("%v (trying again at %s)", r.register.err, r.register.until().Format("15:04"))
}

func (r *retryState) registerFailed(now time.Time, err error) time.Time {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.register.failed(now, err)
}

func (r *retryState) registerSucceeded() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.register = backoff{}
}

// uploadReady reports whether path may be uploaded now (it isn't waiting after a failure).
func (r *retryState) uploadReady(path string, now time.Time) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	b := r.uploads[path]
	return b == nil || b.ready(now)
}

func (r *retryState) uploadFailed(path string, now time.Time, err error) time.Time {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.uploads == nil {
		r.uploads = map[string]*backoff{}
	}
	b := r.uploads[path]
	if b == nil {
		b = &backoff{}
		r.uploads[path] = b
	}
	return b.failed(now, err)
}

func (r *retryState) uploadSucceeded(path string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	delete(r.uploads, path)
	delete(r.rejected, path)
}

// reject remembers that the server turned away this content of path.
func (r *retryState) reject(path, hash string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.rejected == nil {
		r.rejected = map[string]string{}
	}
	r.rejected[path] = hash
	delete(r.uploads, path)
}

func (r *retryState) isRejected(path, hash string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return hash != "" && r.rejected[path] == hash
}

// cachedHash returns the hash of path's content if the file hasn't changed since it was read.
func (r *retryState) cachedHash(path string, st os.FileInfo) (string, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	s, ok := r.seen[path]
	if !ok || !s.mod.Equal(st.ModTime()) || s.size != st.Size() {
		return "", false
	}
	return s.hash, true
}

func (r *retryState) remember(path string, st os.FileInfo, hash string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.seen == nil {
		r.seen = map[string]fileSeen{}
	}
	r.seen[path] = fileSeen{mod: st.ModTime(), size: st.Size(), hash: hash}
}

// retryNow is "Sync now": skip the backoff waits, but not the server's Retry-After, and still
// don't resend content the server turned away.
func (r *retryState) retryNow() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.register.next = time.Time{}
	for _, b := range r.uploads {
		b.next = time.Time{}
	}
}
