package social

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/go-chi/chi/v5"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
)

type Handler struct{ Svc *Service }

func (h *Handler) fail(w http.ResponseWriter, r *http.Request, err error) {
	switch {
	case errors.Is(err, ErrBlocked):
		httpx.Error(w, http.StatusForbidden, "blocked", "blocked")
	case errors.Is(err, ErrPrivate):
		httpx.Error(w, http.StatusForbidden, "profile_private", "this profile is private")
	case errors.Is(err, ErrNotFriends):
		httpx.Error(w, http.StatusForbidden, "not_friends", "you are not friends")
	case errors.Is(err, ErrBadMessage):
		httpx.Error(w, http.StatusBadRequest, "bad_message", "message must be 1-1000 characters")
	case errors.Is(err, wallet.ErrInsufficientFunds):
		httpx.Error(w, http.StatusPaymentRequired, "insufficient_balance", "not enough balance")
	case errors.Is(err, wallet.ErrUnknownGift):
		httpx.Error(w, http.StatusBadRequest, "unknown_gift", "no such gift")
	case errors.Is(err, wallet.ErrDisabled):
		httpx.Error(w, http.StatusServiceUnavailable, "gifts_disabled", "gifts are off")
	case errors.Is(err, ErrSelf), errors.Is(err, ErrBadCursor):
		httpx.Error(w, http.StatusBadRequest, "bad_request", "bad request")
	default:
		httpx.Internal(w, r, err)
	}
}

func ids(r *http.Request) (string, string) {
	return httpx.UserID(r.Context()), chi.URLParam(r, "id")
}

// List: GET /v1/friends
func (h *Handler) List(w http.ResponseWriter, r *http.Request) {
	l, err := h.Svc.List(r.Context(), httpx.UserID(r.Context()))
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, l)
}

// Status: GET /v1/friends/{id}
func (h *Handler) Status(w http.ResponseWriter, r *http.Request) {
	me, other := ids(r)
	st, err := h.Svc.Status(r.Context(), me, other)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"status": st})
}

// Request: POST /v1/friends/{id}: send a request from their public profile.
func (h *Handler) Request(w http.ResponseWriter, r *http.Request) {
	me, other := ids(r)
	st, err := h.Svc.RequestFromProfile(r.Context(), me, other)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"status": st})
}

// Accept: POST /v1/friends/{id}/accept
func (h *Handler) Accept(w http.ResponseWriter, r *http.Request) {
	me, other := ids(r)
	st, err := h.Svc.Status(r.Context(), me, other)
	if err == nil && st == StatusIncoming {
		err = h.Svc.Accept(r.Context(), me, other)
	}
	if err != nil {
		h.fail(w, r, err)
		return
	}
	st, _ = h.Svc.Status(r.Context(), me, other)
	httpx.JSON(w, http.StatusOK, map[string]any{"status": st})
}

// Remove: DELETE /v1/friends/{id} (decline, withdraw or unfriend)
func (h *Handler) Remove(w http.ResponseWriter, r *http.Request) {
	me, other := ids(r)
	if err := h.Svc.Remove(r.Context(), me, other); err != nil {
		h.fail(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// Messages: GET /v1/chats/{id}/messages?before=&limit=
func (h *Handler) Messages(w http.ResponseWriter, r *http.Request) {
	me, other := ids(r)
	before, _ := strconv.ParseInt(r.URL.Query().Get("before"), 10, 64)
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	ms, err := h.Svc.Messages(r.Context(), me, other, before, limit)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"messages": ms})
}

// Send: POST /v1/chats/{id}/messages {body}
func (h *Handler) Send(w http.ResponseWriter, r *http.Request) {
	me, other := ids(r)
	var req struct {
		Body string `json:"body"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	m, err := h.Svc.Send(r.Context(), me, other, req.Body)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusCreated, m)
}

// Gift: POST /v1/chats/{id}/gifts {gift_id}
func (h *Handler) Gift(w http.ResponseWriter, r *http.Request) {
	me, other := ids(r)
	var req struct {
		GiftID string `json:"gift_id"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	m, bal, err := h.Svc.SendGift(r.Context(), me, other, req.GiftID)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusCreated, map[string]any{"message": m, "balance": bal})
}

// Read: POST /v1/chats/{id}/read
func (h *Handler) Read(w http.ResponseWriter, r *http.Request) {
	me, other := ids(r)
	if err := h.Svc.MarkRead(r.Context(), me, other); err != nil {
		h.fail(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// SetCalls: PUT /v1/friends/calls {open}: let friends call me directly.
func (h *Handler) SetCalls(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Open bool `json:"open"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	if err := h.Svc.SetCallsOpen(r.Context(), httpx.UserID(r.Context()), req.Open); err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"open": req.Open})
}
