package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"marketledger/internal/relsig"
)

func testKeys(t *testing.T) (ed25519.PublicKey, ed25519.PrivateKey) {
	t.Helper()
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	return pub, priv
}

func signedRelease(priv ed25519.PrivateKey, name, ver string, body []byte) release {
	sum := sha256.Sum256(body)
	s := hex.EncodeToString(sum[:])
	return release{Name: name, Version: ver, Sha256: s, Signature: relsig.Sign(priv, name, ver, s)}
}

func TestEmbeddedReleaseKeyParses(t *testing.T) {
	if len(releaseKey) != ed25519.PublicKeySize {
		t.Fatal("releasePublicKey isn't a 32-byte Ed25519 key")
	}
}

func TestVerifyRelease(t *testing.T) {
	pub, priv := testKeys(t)
	_, otherPriv := testKeys(t)
	const name = "MarketLedger-mac.zip"
	good := signedRelease(priv, name, "1.2.0", []byte("build"))

	if err := verifyRelease(&good, name, "1.1.9", pub); err != nil {
		t.Fatalf("good release rejected: %v", err)
	}
	upper := good
	upper.Sha256 = strings.ToUpper(good.Sha256)
	if err := verifyRelease(&upper, name, "1.1.9", pub); err != nil {
		t.Fatalf("upper-case sha256 rejected: %v", err)
	}

	otherSum := sha256.Sum256([]byte("evil"))
	bad := map[string]func(r *release){
		"missing signature": func(r *release) { r.Signature = "" },
		"garbage signature": func(r *release) { r.Signature = "not base64!" },
		"short signature":   func(r *release) { r.Signature = "AAAA" },
		"tampered version":  func(r *release) { r.Version = "1.3.0" },
		"tampered sha256":   func(r *release) { r.Sha256 = hex.EncodeToString(otherSum[:]) },
		"bad sha256":        func(r *release) { r.Sha256 = "xyz" },
		"other platform": func(r *release) {
			*r = signedRelease(priv, "MarketLedger-Setup.exe", "1.2.0", []byte("build"))
		},
		"renamed": func(r *release) { r.Name = "MarketLedger-Setup.exe" }, // signature is for the zip
		"other key": func(r *release) {
			*r = signedRelease(otherPriv, name, "1.2.0", []byte("build"))
		},
		"flipped bit": func(r *release) {
			b := []byte(r.Signature)
			if b[0] == 'A' {
				b[0] = 'B'
			} else {
				b[0] = 'A'
			}
			r.Signature = string(b)
		},
	}
	for what, mutate := range bad {
		r := good
		mutate(&r)
		if err := verifyRelease(&r, name, "1.1.9", pub); err == nil {
			t.Errorf("%s: accepted", what)
		}
	}

	for _, running := range []string{"1.2.0", "1.2.1", "2.0"} {
		if err := verifyRelease(&good, name, running, pub); err == nil {
			t.Errorf("1.2.0 accepted while running %s (not newer)", running)
		}
	}
	if err := verifyRelease(&good, name, "1.1.9", nil); err == nil {
		t.Error("accepted with no public key")
	}
}

// The message format is shared with release.sh (through cmd/release-key): pin it.
func TestReleaseMessageFormat(t *testing.T) {
	got := string(relsig.Message("MarketLedger-mac.zip", "0.12.0", "ABCDEF"))
	if got != "marketledger-release\nMarketLedger-mac.zip\n0.12.0\nabcdef" {
		t.Fatalf("message = %q", got)
	}
}

// availableUpdate against a server: offers a signed newer build, refuses a tampered one, ignores
// an older one, and a failing releases.json is an error rather than "up to date".
func TestAvailableUpdate(t *testing.T) {
	pub, priv := testKeys(t)
	oldKey, oldVersion := releaseKey, version
	releaseKey, version = pub, "1.0.0"
	defer func() { releaseKey, version = oldKey, oldVersion }()

	var rels []release
	status := 200
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(status)
		_ = json.NewEncoder(w).Encode(rels)
	}))
	defer srv.Close()
	t.Setenv("MARKETLEDGER_SERVER", srv.URL)
	a := testApp(t)

	good := signedRelease(priv, releaseName(), "1.1.0", []byte("build"))
	rels = []release{good}
	if r, err := a.availableUpdate(); err != nil || r == nil || r.Version != "1.1.0" {
		t.Fatalf("signed update: %v %v", r, err)
	}

	tampered := good
	tampered.Version = "1.2.0"
	rels = []release{tampered}
	if r, err := a.availableUpdate(); r != nil || !updateRefused(err) {
		t.Fatalf("tampered update: %v %v", r, err)
	}

	unsigned := good
	unsigned.Signature = ""
	rels = []release{unsigned}
	if r, err := a.availableUpdate(); r != nil || !updateRefused(err) {
		t.Fatalf("unsigned update: %v %v", r, err)
	}

	rels = []release{signedRelease(priv, releaseName(), "1.0.0", []byte("build"))}
	if r, err := a.availableUpdate(); r != nil || err != nil {
		t.Fatalf("same version: %v %v", r, err)
	}

	status = 500
	rels = []release{good}
	if r, err := a.availableUpdate(); r != nil || err == nil || updateRefused(err) {
		t.Fatalf("server error: %v %v", r, err)
	}
}

// Against a real server (see AGENTS.md "Running locally"), with a release published the way
// release.sh does it: MARKETLEDGER_E2E_SERVER=http://127.0.0.1:8099 MARKETLEDGER_E2E_RUNNING=0.0.1
// go test -run TestE2EUpdate. Uses the embedded public key; downloads but installs nothing.
func TestE2EUpdate(t *testing.T) {
	srv := os.Getenv("MARKETLEDGER_E2E_SERVER")
	if srv == "" {
		t.Skip("MARKETLEDGER_E2E_SERVER not set")
	}
	oldVersion := version
	version = os.Getenv("MARKETLEDGER_E2E_RUNNING")
	defer func() { version = oldVersion }()
	t.Setenv("MARKETLEDGER_SERVER", srv)
	a := testApp(t)
	r, err := a.availableUpdate()
	if os.Getenv("MARKETLEDGER_E2E_EXPECT") == "refused" {
		if !updateRefused(err) {
			t.Fatalf("expected a refusal, got %v %v", r, err)
		}
		t.Logf("refused as expected: %v", err)
		return
	}
	if err != nil || r == nil {
		t.Fatalf("availableUpdate: %v %v", r, err)
	}
	path, err := a.download(r)
	if err != nil {
		t.Fatal(err)
	}
	defer os.Remove(path)
	t.Logf("accepted %s %s, downloaded and checksum-checked to %s", r.Name, r.Version, path)
}
