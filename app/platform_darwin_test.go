package main

import (
	"os"
	"testing"
)

// verifyBundle rejects apps not signed by our team; accepts an installed release, if there is one.
func TestVerifyBundle(t *testing.T) {
	if err := verifyBundle("/System/Applications/Calculator.app"); err == nil {
		t.Error("accepted an app signed by someone else")
	}
	if err := verifyBundle(t.TempDir()); err == nil {
		t.Error("accepted an unsigned folder")
	}
	const installed = "/Applications/Market Ledger.app"
	if _, err := os.Stat(installed); err != nil {
		t.Skip("no installed release to check the requirement against")
	}
	if err := verifyBundle(installed); err != nil {
		t.Errorf("rejected the installed release: %v", err)
	}
}
