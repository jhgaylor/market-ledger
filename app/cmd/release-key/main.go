// release-key makes and uses the Ed25519 key that signs app releases (see internal/relsig).
// The private key never leaves the release machine; the app embeds only the public key
// (releasePublicKey in update.go).
//
//	go run ./cmd/release-key new  [key]                         create the key if it doesn't exist; print the public key
//	go run ./cmd/release-key pub  [key]                         print the public key
//	go run ./cmd/release-key sign  key name version sha256      print the base64 signature of a release
//
// key defaults to ~/.config/marketledger/release-signing.key (PKCS#8 PEM, mode 600). Back it up:
// losing it means installed apps can't be updated in place any more (people would reinstall by
// hand from the site after a new key ships).
package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"fmt"
	"os"
	"path/filepath"

	"marketledger/internal/relsig"
)

func defaultPath() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".config", "marketledger", "release-signing.key")
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: release-key new [key] | pub [key] | sign key name version sha256")
	os.Exit(2)
}

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	path := defaultPath()
	if len(os.Args) > 2 && os.Args[1] != "sign" {
		path = os.Args[2]
	}
	var err error
	switch os.Args[1] {
	case "new":
		err = create(path)
		if err == nil {
			err = printPub(path)
		}
	case "pub":
		err = printPub(path)
	case "sign":
		if len(os.Args) != 6 {
			usage()
		}
		err = sign(os.Args[2], os.Args[3], os.Args[4], os.Args[5])
	default:
		usage()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "release-key:", err)
		os.Exit(1)
	}
}

func create(path string) error {
	if _, err := os.Stat(path); err == nil {
		fmt.Fprintln(os.Stderr, "release-key: keeping the existing key at", path)
		return nil
	}
	_, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	der, err := x509.MarshalPKCS8PrivateKey(priv)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	// O_EXCL: never overwrite a key that appeared since the check above.
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	if err := pem.Encode(f, &pem.Block{Type: "PRIVATE KEY", Bytes: der}); err != nil {
		f.Close()
		return err
	}
	fmt.Fprintln(os.Stderr, "release-key: created", path, "(back it up)")
	return f.Close()
}

func load(path string) (ed25519.PrivateKey, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	blk, _ := pem.Decode(b)
	if blk == nil {
		return nil, errors.New(path + ": not a PEM file")
	}
	k, err := x509.ParsePKCS8PrivateKey(blk.Bytes)
	if err != nil {
		return nil, err
	}
	priv, ok := k.(ed25519.PrivateKey)
	if !ok {
		return nil, errors.New(path + ": not an Ed25519 key")
	}
	return priv, nil
}

func printPub(path string) error {
	priv, err := load(path)
	if err != nil {
		return err
	}
	fmt.Println(base64.StdEncoding.EncodeToString(priv.Public().(ed25519.PublicKey)))
	return nil
}

func sign(path, name, version, sum string) error {
	if b, err := hex.DecodeString(sum); err != nil || len(b) != 32 {
		return errors.New("sha256 must be 64 hex digits")
	}
	priv, err := load(path)
	if err != nil {
		return err
	}
	sig := relsig.Sign(priv, name, version, sum)
	// Check our own work against the public key the app will use.
	if err := relsig.Verify(priv.Public().(ed25519.PublicKey), name, version, sum, sig); err != nil {
		return err
	}
	fmt.Println(sig)
	return nil
}
