package auth

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/base64"
	"encoding/json"
	"math/big"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// fakeGoogle serves one signing key as JWKS and signs tokens with it.
func fakeGoogle(t *testing.T) (*GoogleVerifier, func(jwt.MapClaims) string) {
	t.Helper()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]any{"keys": []map[string]string{{
			"kid": "k1", "kty": "RSA", "alg": "RS256",
			"n": base64.RawURLEncoding.EncodeToString(key.N.Bytes()),
			"e": base64.RawURLEncoding.EncodeToString(big.NewInt(int64(key.E)).Bytes()),
		}}})
	}))
	t.Cleanup(srv.Close)
	v := &GoogleVerifier{ClientIDs: []string{"web-client", "ios-client"}, CertsURL: srv.URL}
	sign := func(c jwt.MapClaims) string {
		tok := jwt.NewWithClaims(jwt.SigningMethodRS256, c)
		tok.Header["kid"] = "k1"
		s, err := tok.SignedString(key)
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	return v, sign
}

func TestGoogleVerify(t *testing.T) {
	v, sign := fakeGoogle(t)
	ctx := context.Background()
	good := func() jwt.MapClaims {
		return jwt.MapClaims{
			"iss": "https://accounts.google.com", "aud": "ios-client", "sub": "123",
			"email": "a@example.com", "email_verified": true,
			"exp": time.Now().Add(time.Hour).Unix(), "iat": time.Now().Unix(),
		}
	}

	id, err := v.Verify(ctx, sign(good()))
	if err != nil || id.Sub != "123" || id.Email != "a@example.com" {
		t.Fatalf("good token: %+v %v", id, err)
	}

	c := good()
	c["iss"] = "accounts.google.com"
	c["email_verified"] = false
	if id, err := v.Verify(ctx, sign(c)); err != nil || id.Email != "" {
		t.Fatalf("short issuer, unverified email: %+v %v", id, err)
	}

	bad := map[string]func(jwt.MapClaims){
		"wrong audience": func(c jwt.MapClaims) { c["aud"] = "someone-else" },
		"wrong issuer":   func(c jwt.MapClaims) { c["iss"] = "https://evil.example" },
		"expired":        func(c jwt.MapClaims) { c["exp"] = time.Now().Add(-time.Hour).Unix() },
		"expired, short issuer": func(c jwt.MapClaims) {
			c["iss"] = "accounts.google.com"
			c["exp"] = time.Now().Add(-time.Hour).Unix()
		},
		"no subject": func(c jwt.MapClaims) { delete(c, "sub") },
		"no expiry":  func(c jwt.MapClaims) { delete(c, "exp") },
	}
	for name, mutate := range bad {
		c := good()
		mutate(c)
		if _, err := v.Verify(ctx, sign(c)); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}

	// Signed by someone else's key.
	_, signOther := fakeGoogle(t)
	if _, err := v.Verify(ctx, signOther(good())); err == nil {
		t.Error("foreign signature accepted")
	}
	if _, err := (&GoogleVerifier{}).Verify(ctx, sign(good())); err == nil {
		t.Error("accepted with no client IDs configured")
	}
}
