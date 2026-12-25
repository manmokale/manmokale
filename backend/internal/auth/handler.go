package auth

import (
	"context"
	"errors"
	"net/http"
	"regexp"
	"strings"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

// UserStore is what auth needs from the user package.
type UserStore interface {
	FindOrCreateByPhone(ctx context.Context, phone string) (id string, created bool, err error)
	FindOrCreateByGoogle(ctx context.Context, sub, email string) (id string, created bool, err error)
	Me(ctx context.Context, id string) (any, error)
	AcceptTerms(ctx context.Context, id string, version int) error
}

type Handler struct {
	OTP     *OTPStore
	Tokens  Tokens
	Users   UserStore
	DevMode bool
	Google  *GoogleVerifier
	// TermsVersion: the current terms; a login that accepted them records it.
	TermsVersion func() int
}

var e164 = regexp.MustCompile(`^\+[1-9][0-9]{7,14}$`)

// NormalizePhone accepts "+919876543210" or a bare 10-digit Indian number.
func NormalizePhone(p string) (string, bool) {
	p = strings.NewReplacer(" ", "", "-", "").Replace(p)
	if len(p) == 10 && !strings.HasPrefix(p, "+") {
		p = "+91" + p
	}
	return p, e164.MatchString(p)
}

func (h *Handler) RequestOTP(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Phone string `json:"phone"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	phone, ok := NormalizePhone(req.Phone)
	if !ok {
		httpx.Error(w, http.StatusBadRequest, "invalid_phone", "invalid phone number")
		return
	}
	code, err := h.OTP.Request(phone)
	if errors.Is(err, ErrOTPCooldown) {
		httpx.Error(w, http.StatusTooManyRequests, "otp_cooldown", "wait before requesting another OTP")
		return
	}
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	resp := map[string]any{"phone": phone, "sent": true}
	if h.DevMode {
		resp["dev_code"] = code
	}
	httpx.JSON(w, http.StatusOK, resp)
}

func (h *Handler) VerifyOTP(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Phone string `json:"phone"`
		Code  string `json:"code"`
		// The terms version accepted on the login screen (0: none).
		TermsVersion int `json:"terms_version"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	phone, ok := NormalizePhone(req.Phone)
	if !ok {
		httpx.Error(w, http.StatusBadRequest, "invalid_phone", "invalid phone number")
		return
	}
	if err := h.OTP.Verify(phone, strings.TrimSpace(req.Code)); err != nil {
		httpx.Error(w, http.StatusUnauthorized, "otp_invalid", "invalid or expired OTP")
		return
	}
	id, created, err := h.Users.FindOrCreateByPhone(r.Context(), phone)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	h.loggedIn(w, r, id, created, req.TermsVersion)
}

// GoogleLogin: POST /v1/auth/google {id_token}: signs in with a Google ID
// token from Sign in with Google, creating the account the first time.
func (h *Handler) GoogleLogin(w http.ResponseWriter, r *http.Request) {
	var req struct {
		IDToken      string `json:"id_token"`
		TermsVersion int    `json:"terms_version"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	if !h.Google.Enabled() {
		httpx.Error(w, http.StatusNotFound, "google_disabled", "Google sign-in is not set up")
		return
	}
	g, err := h.Google.Verify(r.Context(), strings.TrimSpace(req.IDToken))
	if err != nil {
		httpx.Error(w, http.StatusUnauthorized, "invalid_google_token", "Google sign-in failed")
		return
	}
	id, created, err := h.Users.FindOrCreateByGoogle(r.Context(), g.Sub, g.Email)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	h.loggedIn(w, r, id, created, req.TermsVersion)
}

// loggedIn answers a successful login with our token and the profile, first
// recording the terms if the login screen had them accepted. (An app that
// didn't send them shows the terms after login: the profile says so.)
func (h *Handler) loggedIn(w http.ResponseWriter, r *http.Request, id string, created bool, terms int) {
	if h.Tokens.Blocked.Has(id) {
		httpx.Error(w, http.StatusForbidden, "account_suspended", "this account is suspended")
		return
	}
	if terms > 0 && terms == h.TermsVersion() {
		if err := h.Users.AcceptTerms(r.Context(), id, terms); err != nil {
			httpx.Internal(w, r, err)
			return
		}
	}
	token, err := h.Tokens.Issue(id)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	me, err := h.Users.Me(r.Context(), id)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"token": token, "is_new": created, "user": me})
}
