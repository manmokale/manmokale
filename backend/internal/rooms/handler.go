package rooms

import (
	"errors"
	"net/http"
	"regexp"

	"github.com/go-chi/chi/v5"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
)

// Handler serves /v1/rooms.
type Handler struct{ Svc *Service }

func (h *Handler) fail(w http.ResponseWriter, r *http.Request, err error) {
	for _, e := range []struct {
		err    error
		status int
		msg    string
	}{
		{ErrDisabled, http.StatusServiceUnavailable, "rooms are not available right now"},
		{ErrNotFound, http.StatusNotFound, "no such room"},
		{ErrEnded, http.StatusGone, "this room has ended"},
		{ErrFull, http.StatusConflict, "this room is full"},
		{ErrBanned, http.StatusForbidden, "you were removed from this room"},
		{ErrFeeChanged, http.StatusConflict, "the room's fee has changed"},
		{ErrAlreadyHosting, http.StatusConflict, "you are already hosting a room"},
		{ErrTooManySpeakers, http.StatusConflict, "this room has as many speakers as it can"},
		{ErrNotHost, http.StatusForbidden, "only the host can do this"},
		{ErrNotMember, http.StatusNotFound, "they aren't in this room"},
		{ErrBadTitle, http.StatusBadRequest, "give the room a name"},
		{ErrBadPrice, http.StatusBadRequest, "that price can't be used"},
		{ErrBadAccess, http.StatusBadRequest, "who can join: open or approval"},
		{ErrNoRequest, http.StatusNotFound, "they aren't asking to join any more"},
		{ErrBadEmoji, http.StatusBadRequest, "that emoji can't be sent"},
		{ErrGiftTarget, http.StatusBadRequest, "gifts go to someone speaking"},
		{ErrBadText, http.StatusBadRequest, "write something (up to 300 characters)"},
	} {
		if errors.Is(err, e.err) {
			httpx.Error(w, e.status, e.err.Error(), e.msg)
			return
		}
	}
	switch {
	case errors.Is(err, wallet.ErrInsufficientFunds):
		httpx.Error(w, http.StatusPaymentRequired, "insufficient_balance", "not enough balance")
	case errors.Is(err, wallet.ErrUnknownGift):
		httpx.Error(w, http.StatusBadRequest, "unknown_gift", "no such gift")
	case errors.Is(err, wallet.ErrDisabled):
		httpx.Error(w, http.StatusServiceUnavailable, "wallet_disabled", "payments are off")
	default:
		httpx.Internal(w, r, err)
	}
}

// List: GET /v1/rooms
func (h *Handler) List(w http.ResponseWriter, r *http.Request) {
	out, err := h.Svc.List(r.Context())
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"rooms": out})
}

// Create: POST /v1/rooms {title, fee_kind: free|once|minute, fee}
func (h *Handler) Create(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Title   string `json:"title"`
		FeeKind string `json:"fee_kind"`
		Fee     int64  `json:"fee"`
		Access  string `json:"access"` // open (default) | approval
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	out, err := h.Svc.Create(r.Context(), httpx.UserID(r.Context()), req.Title, req.FeeKind, req.Fee, req.Access)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusCreated, out)
}

// Get: GET /v1/rooms/{id} (join requests only for its hosts and co-hosts)
func (h *Handler) Get(w http.ResponseWriter, r *http.Request) {
	id := chi.URLParam(r, "id")
	out, err := h.Svc.Get(r.Context(), id)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	if role, err := h.Svc.presentRole(r.Context(), id, httpx.UserID(r.Context())); err != nil ||
		(role != RoleHost && role != RoleCohost) {
		out.Requests = nil
	}
	httpx.JSON(w, http.StatusOK, out)
}

// Join: POST /v1/rooms/{id}/join {fee}: fee is the fee the app showed (0 for
// a free room); a different fee now charges nothing (fee_changed).
func (h *Handler) Join(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Fee int64 `json:"fee"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	out, err := h.Svc.Join(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"), req.Fee)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, out)
}

func (h *Handler) done(w http.ResponseWriter, r *http.Request, err error) {
	if err != nil {
		h.fail(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// Leave: POST /v1/rooms/{id}/leave (the host leaving ends the room)
func (h *Handler) Leave(w http.ResponseWriter, r *http.Request) {
	h.done(w, r, h.Svc.Leave(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id")))
}

// End: POST /v1/rooms/{id}/end (host)
func (h *Handler) End(w http.ResponseWriter, r *http.Request) {
	h.done(w, r, h.Svc.End(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id")))
}

// Hand: POST /v1/rooms/{id}/hand {up}
func (h *Handler) Hand(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Up bool `json:"up"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	h.done(w, r, h.Svc.RaiseHand(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"), req.Up))
}

// Role: POST /v1/rooms/{id}/members/{user}/role {role: cohost|speaker|listener}
func (h *Handler) Role(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Role string `json:"role"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	h.done(w, r, h.Svc.SetRole(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"),
		chi.URLParam(r, "user"), req.Role))
}

// Kick: POST /v1/rooms/{id}/members/{user}/kick (host)
func (h *Handler) Kick(w http.ResponseWriter, r *http.Request) {
	h.done(w, r, h.Svc.Kick(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"), chi.URLParam(r, "user")))
}

// Approve / Reject: POST /v1/rooms/{id}/requests/{user}/approve|reject
func (h *Handler) Approve(w http.ResponseWriter, r *http.Request) {
	h.done(w, r, h.Svc.Answer(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"), chi.URLParam(r, "user"), true))
}

func (h *Handler) Reject(w http.ResponseWriter, r *http.Request) {
	h.done(w, r, h.Svc.Answer(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"), chi.URLParam(r, "user"), false))
}

// Lower: POST /v1/rooms/{id}/members/{user}/lower: turn down a raised hand
func (h *Handler) Lower(w http.ResponseWriter, r *http.Request) {
	h.done(w, r, h.Svc.LowerHand(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"), chi.URLParam(r, "user")))
}

// React: POST /v1/rooms/{id}/react {emoji}
func (h *Handler) React(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Emoji string `json:"emoji"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	h.done(w, r, h.Svc.React(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"), req.Emoji))
}

// Gifters: GET /v1/rooms/{id}/gifts -> {gifters: [...]}, the most generous
// first.
func (h *Handler) Gifters(w http.ResponseWriter, r *http.Request) {
	out, err := h.Svc.Gifters(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"gifters": out})
}

// Chat: POST /v1/rooms/{id}/chat {text}: live, to whoever is in the room
// now; not stored.
func (h *Handler) Chat(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Text string `json:"text"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	h.done(w, r, h.Svc.Chat(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"), req.Text))
}

// Gift: POST /v1/rooms/{id}/gift {gift_id, to} -> {gift, balance}
func (h *Handler) Gift(w http.ResponseWriter, r *http.Request) {
	var req struct {
		GiftID string `json:"gift_id"`
		To     string `json:"to"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	if !uuidRe.MatchString(req.To) {
		h.fail(w, r, ErrNotMember)
		return
	}
	g, err := h.Svc.Gift(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"), req.To, req.GiftID)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"gift": g, "balance": g.Balance})
}

var uuidRe = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

// IDs answers 404 for a room or user id that isn't a UUID, before anything
// reaches the database.
func (h *Handler) IDs(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		for _, k := range []string{"id", "user"} {
			if v := chi.URLParam(r, k); v != "" && !uuidRe.MatchString(v) {
				h.fail(w, r, map[string]error{"id": ErrNotFound, "user": ErrNotMember}[k])
				return
			}
		}
		next.ServeHTTP(w, r)
	})
}
