// Package auth implements phone OTP login and JWT access tokens.
package auth

import (
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

type Tokens struct {
	Secret []byte
	TTL    time.Duration
	// Blocked: suspended and banned accounts, refused even with a valid token.
	Blocked *Blocklist
}

func (t Tokens) Issue(userID string) (string, error) {
	now := time.Now()
	return jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.RegisteredClaims{
		Subject:   userID,
		IssuedAt:  jwt.NewNumericDate(now),
		ExpiresAt: jwt.NewNumericDate(now.Add(t.TTL)),
	}).SignedString(t.Secret)
}

func (t Tokens) Verify(token string) (string, error) {
	var claims jwt.RegisteredClaims
	_, err := jwt.ParseWithClaims(token, &claims, func(*jwt.Token) (any, error) { return t.Secret, nil },
		jwt.WithValidMethods([]string{jwt.SigningMethodHS256.Alg()}))
	if err != nil {
		return "", err
	}
	if claims.Subject == "" {
		return "", errors.New("missing subject")
	}
	if t.Blocked.Has(claims.Subject) {
		return "", ErrSuspended
	}
	return claims.Subject, nil
}

// TokenFromRequest reads "Authorization: Bearer x" or, for WebSockets, ?token=x.
func TokenFromRequest(r *http.Request) string {
	if h := r.Header.Get("Authorization"); strings.HasPrefix(h, "Bearer ") {
		return strings.TrimPrefix(h, "Bearer ")
	}
	return r.URL.Query().Get("token")
}

// Middleware rejects requests without a valid token and puts the user ID in the context.
func (t Tokens) Middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		uid, err := t.Verify(TokenFromRequest(r))
		if errors.Is(err, ErrSuspended) {
			httpx.Error(w, http.StatusForbidden, "account_suspended", "this account is suspended")
			return
		}
		if err != nil {
			httpx.Error(w, http.StatusUnauthorized, "unauthorized", "invalid or missing token")
			return
		}
		next.ServeHTTP(w, r.WithContext(httpx.WithUserID(r.Context(), uid)))
	})
}
