package main

import (
	"os"
	"strings"
	"testing"

	"github.com/pavanyewale/manmokale/backend/internal/config"
	"github.com/pavanyewale/manmokale/backend/internal/settings"
)

// Every section's file default passes its own checks, and no secret ends
// up in the text admins see.
func TestSettingsDefaults(t *testing.T) {
	if err := os.Chdir("../.."); err != nil {
		t.Fatal(err)
	}
	cfg, err := config.Load("config/config.yaml")
	if err != nil {
		t.Fatal(err)
	}
	ls, err := newLiveSettings("config/config.yaml", cfg, nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"users", "uploads", "otp", "calls", "billing", "wallet", "matching", "rooms", "topics", "themes", "languages", "terms"} {
		sec := sectionFor(t, ls, key)
		if len(sec.Default) == 0 {
			t.Errorf("%s: empty default", key)
		}
		for _, secret := range []string{"dummy_secret", "admin_token:", "dev_mode", "ice_servers", "jwt_secret", "api_secret"} {
			if strings.Contains(string(sec.Default), secret) {
				t.Errorf("%s: default shows %s", key, secret)
			}
		}
		apply, err := sec.Check(sec.Default)
		if err != nil {
			t.Fatalf("%s: %v\n%s", key, err, sec.Default)
		}
		apply()
	}
	// A typo is refused.
	if _, err := sectionFor(t, ls, "rooms").Check([]byte("max_speakerz: 3\n")); err == nil {
		t.Error("an unknown field should be refused")
	}
	// Saving the wallet can't swap the payment secret.
	if _, err := sectionFor(t, ls, "wallet").Check([]byte("payments: {provider: dummy, dummy_secret: x}\n")); err != nil {
		t.Fatal(err)
	}
	apply, _ := sectionFor(t, ls, "wallet").Check([]byte("payments: {provider: dummy, dummy_secret: x}\n"))
	apply()
	if ls.wallet.Get().Payments.DummySecret != cfg.Wallet.Payments.DummySecret {
		t.Error("the payment secret came from the admin's text")
	}
	// The terms follow the minimum age.
	apply, err = sectionFor(t, ls, "users").Check([]byte("min_age: 21\n"))
	if err != nil {
		t.Fatal(err)
	}
	apply()
	if d := ls.terms.Get().Languages["en"]; !strings.Contains(d.Sections[0].Body, "21") {
		t.Error("terms did not pick up the new minimum age")
	}
}

func sectionFor(t *testing.T, ls *liveSettings, key string) *settings.Section {
	t.Helper()
	sec := ls.store.Section(key)
	if sec == nil {
		t.Fatalf("no section %s", key)
	}
	return sec
}
