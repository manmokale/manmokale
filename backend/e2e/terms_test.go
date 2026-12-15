//go:build e2e

package e2e

import (
	"fmt"
	"math/rand"
	"strings"
	"testing"
)

// The terms are public; accepting them at login is recorded, an account that
// hasn't is told so, and only the current version can be accepted.
func TestTerms(t *testing.T) {
	var tc struct {
		Version  int    `json:"version"`
		Lang     string `json:"lang"`
		Title    string `json:"title"`
		Sections []struct {
			Heading string `json:"heading"`
			Body    string `json:"body"`
		} `json:"sections"`
	}
	if c := call(t, "GET", "/v1/terms?lang=mr", "", nil, &tc); c != 200 || tc.Version < 1 || tc.Title == "" || len(tc.Sections) == 0 {
		t.Fatalf("terms: %d %+v", c, tc)
	}
	for _, s := range tc.Sections {
		if strings.Contains(s.Heading+s.Body, "{") {
			t.Fatalf("unfilled placeholder in %q", s.Heading)
		}
	}

	type me struct {
		TermsVersion  int  `json:"terms_version"`
		TermsCurrent  int  `json:"terms_current"`
		TermsAccepted bool `json:"terms_accepted"`
	}
	otpLogin := func(terms int) (string, me) {
		phone := fmt.Sprintf("9%09d", rand.Intn(1_000_000_000))
		var otp struct {
			DevCode string `json:"dev_code"`
		}
		call(t, "POST", "/v1/auth/otp/request", "", map[string]string{"phone": phone}, &otp)
		var v struct {
			Token string `json:"token"`
			User  me     `json:"user"`
		}
		body := map[string]any{"phone": phone, "code": otp.DevCode}
		if terms > 0 {
			body["terms_version"] = terms
		}
		if c := call(t, "POST", "/v1/auth/otp/verify", "", body, &v); c != 200 {
			t.Fatalf("verify: %d", c)
		}
		return v.Token, v.User
	}

	// Accepted on the login screen: recorded.
	if _, u := otpLogin(tc.Version); !u.TermsAccepted || u.TermsVersion != tc.Version || u.TermsCurrent != tc.Version {
		t.Fatalf("login with terms: %+v", u)
	}

	// Not accepted (an older app): the profile says so, then they accept.
	token, u := otpLogin(0)
	if u.TermsAccepted || u.TermsCurrent != tc.Version {
		t.Fatalf("login without terms: %+v", u)
	}
	if c := call(t, "POST", "/v1/me/terms", token, map[string]int{"version": tc.Version + 1}, nil); c != 409 {
		t.Fatalf("accepting a version that isn't current: %d, want 409", c)
	}
	var after me
	if c := call(t, "POST", "/v1/me/terms", token, map[string]int{"version": tc.Version}, &after); c != 200 || !after.TermsAccepted {
		t.Fatalf("accept: %d %+v", c, after)
	}
}
