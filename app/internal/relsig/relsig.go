// Package relsig is the release signature format shared by the app (which verifies) and
// cmd/release-key (which release.sh uses to sign).
//
// A release is signed with Ed25519 over a short canonical message naming exactly what it vouches
// for: the file name (so a Windows build can't be passed off as the Mac one), the version (so an
// old build can't be replayed as a new one) and the build's sha256 (so the bytes can't change).
// The signature travels as standard base64.
package relsig

import (
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	"strings"
)

// Message is what gets signed: "marketledger-release\n<name>\n<version>\n<sha256 lower-case hex>".
func Message(name, version, sha256hex string) []byte {
	return []byte("marketledger-release\n" + name + "\n" + version + "\n" + strings.ToLower(sha256hex))
}

// Sign returns the base64 signature of a release.
func Sign(priv ed25519.PrivateKey, name, version, sha256hex string) string {
	return base64.StdEncoding.EncodeToString(ed25519.Sign(priv, Message(name, version, sha256hex)))
}

// Verify checks a base64 signature of a release against a public key.
func Verify(pub ed25519.PublicKey, name, version, sha256hex, sig string) error {
	if sig == "" {
		return errors.New("the release isn't signed")
	}
	if len(pub) != ed25519.PublicKeySize {
		return errors.New("no valid release public key")
	}
	raw, err := base64.StdEncoding.DecodeString(sig)
	if err != nil || len(raw) != ed25519.SignatureSize {
		return errors.New("the release signature is malformed")
	}
	if !ed25519.Verify(pub, Message(name, version, sha256hex), raw) {
		return errors.New("the release signature doesn't match")
	}
	return nil
}

// ParsePublicKey decodes a base64 Ed25519 public key (32 bytes).
func ParsePublicKey(b64 string) (ed25519.PublicKey, error) {
	raw, err := base64.StdEncoding.DecodeString(b64)
	if err != nil || len(raw) != ed25519.PublicKeySize {
		return nil, errors.New("not a base64 Ed25519 public key")
	}
	return ed25519.PublicKey(raw), nil
}
