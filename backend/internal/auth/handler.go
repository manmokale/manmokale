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
	Me(ctx context.Context, id string) (any, error)
}

type Handler struct {
	OTP     *OTPStore
	Tokens  Tokens
	Users   UserStore
	DevMode bool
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
