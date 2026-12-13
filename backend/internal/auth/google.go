package auth

import (
	"context"
	"crypto/rsa"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net/http"
	"slices"
	"sync"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// GoogleCertsURL serves Google's current ID-token signing keys (JWKS).
const GoogleCertsURL = "https://www.googleapis.com/oauth2/v3/certs"

// GoogleIdentity is who a verified Google ID token belongs to.
type GoogleIdentity struct {
	Sub   string // stable Google account ID
	Email string // empty unless Google has verified it
	Name  string
}

// GoogleVerifier checks Google ID tokens from Sign in with Google: signed by
// Google, issued by Google, for one of our OAuth clients, and not expired.
type GoogleVerifier struct {
	ClientIDs []string // web, iOS, Android: the token's audience must be one
	CertsURL  string   // default GoogleCertsURL
	HTTP      *http.Client

	mu      sync.Mutex
	keys    map[string]*rsa.PublicKey
	fetched time.Time
}

var ErrGoogleToken = errors.New("invalid_google_token")

// Enabled reports whether any client ID is configured.
func (g *GoogleVerifier) Enabled() bool { return g != nil && len(g.ClientIDs) > 0 }

type googleClaims struct {
	Email         string `json:"email"`
	EmailVerified any    `json:"email_verified"` // bool, or "true" in older tokens
	Name          string `json:"name"`
	jwt.RegisteredClaims
}

func (g *GoogleVerifier) Verify(ctx context.Context, idToken string) (*GoogleIdentity, error) {
	if !g.Enabled() {
		return nil, ErrGoogleToken
	}
	var c googleClaims
	_, err := jwt.ParseWithClaims(idToken, &c, func(t *jwt.Token) (any, error) {
		kid, _ := t.Header["kid"].(string)
		return g.key(ctx, kid)
	},
		jwt.WithValidMethods([]string{jwt.SigningMethodRS256.Alg()}),
		jwt.WithExpirationRequired(),
		jwt.WithLeeway(time.Minute),
	)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrGoogleToken, err)
	}
	// Google uses either form of its issuer.
	if c.Issuer != "https://accounts.google.com" && c.Issuer != "accounts.google.com" {
		return nil, ErrGoogleToken
	}
	ok := false
	for _, aud := range c.Audience {
		if slices.Contains(g.ClientIDs, aud) {
			ok = true
		}
	}
	if !ok || c.Subject == "" {
		return nil, ErrGoogleToken
	}
	id := &GoogleIdentity{Sub: c.Subject, Name: c.Name}
	if v, _ := c.EmailVerified.(bool); v || c.EmailVerified == "true" {
		id.Email = c.Email
	}
	return id, nil
}

// key returns the signing key kid, refetching Google's keys when it is
// unknown (they rotate) but at most once a minute.
func (g *GoogleVerifier) key(ctx context.Context, kid string) (*rsa.PublicKey, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if k, ok := g.keys[kid]; ok {
		return k, nil
	}
	if time.Since(g.fetched) < time.Minute && g.keys != nil {
		return nil, ErrGoogleToken
	}
	keys, err := g.fetch(ctx)
	if err != nil {
		return nil, err
	}
	g.keys, g.fetched = keys, time.Now()
	if k, ok := keys[kid]; ok {
		return k, nil
	}
	return nil, ErrGoogleToken
}

func (g *GoogleVerifier) fetch(ctx context.Context) (map[string]*rsa.PublicKey, error) {
	url := g.CertsURL
	if url == "" {
		url = GoogleCertsURL
	}
	client := g.HTTP
	if client == nil {
		client = &http.Client{Timeout: 10 * time.Second}
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("google certs: %s", resp.Status)
	}
	var set struct {
		Keys []struct {
			Kid string `json:"kid"`
			Kty string `json:"kty"`
			N   string `json:"n"`
			E   string `json:"e"`
		} `json:"keys"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&set); err != nil {
		return nil, err
	}
	out := map[string]*rsa.PublicKey{}
	for _, k := range set.Keys {
		if k.Kty != "RSA" {
			continue
		}
		n, err1 := base64.RawURLEncoding.DecodeString(k.N)
		e, err2 := base64.RawURLEncoding.DecodeString(k.E)
		if err1 != nil || err2 != nil {
			continue
		}
		out[k.Kid] = &rsa.PublicKey{N: new(big.Int).SetBytes(n), E: int(new(big.Int).SetBytes(e).Int64())}
	}
	return out, nil
}
