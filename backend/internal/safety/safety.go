// Package safety handles block and report. Blocks are honoured by matching.
package safety

import (
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

type Handler struct{ Pool *pgxpool.Pool }

var reasons = map[string]bool{"abuse": true, "spam": true, "underage": true, "other": true}

func (h *Handler) Block(w http.ResponseWriter, r *http.Request) {
	me, other := httpx.UserID(r.Context()), chi.URLParam(r, "id")
	if other == me {
		httpx.Error(w, http.StatusBadRequest, "bad_request", "cannot block yourself")
		return
	}
	if _, err := h.Pool.Exec(r.Context(),
		`INSERT INTO blocks (blocker_id, blocked_id) VALUES ($1, $2) ON CONFLICT DO NOTHING`, me, other); err != nil {
		httpx.Error(w, http.StatusBadRequest, "bad_request", "unknown user")
		return
	}
	// Blocking also ends any friendship (and with it, the chat).
	_, _ = h.Pool.Exec(r.Context(), `DELETE FROM friendships WHERE user_a=LEAST($1::uuid,$2::uuid) AND user_b=GREATEST($1::uuid,$2::uuid)`, me, other)
	w.WriteHeader(http.StatusNoContent)
}

func (h *Handler) Report(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Reason  string  `json:"reason"`
		Details string  `json:"details"`
		CallID  *string `json:"call_id"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	if !reasons[req.Reason] || len(req.Details) > 1000 {
		httpx.Error(w, http.StatusBadRequest, "bad_request", "invalid reason")
		return
	}
	me, other := httpx.UserID(r.Context()), chi.URLParam(r, "id")
	if req.CallID != nil {
		// Only allow reporting a call the reporter was actually on.
		var ok bool
		if err := h.Pool.QueryRow(r.Context(), `SELECT EXISTS(SELECT 1 FROM calls WHERE id=$1 AND
			((caller_id=$2 AND callee_id=$3) OR (caller_id=$3 AND callee_id=$2)))`, *req.CallID, me, other).Scan(&ok); err != nil || !ok {
			req.CallID = nil
		}
	}
	if _, err := h.Pool.Exec(r.Context(),
		`INSERT INTO reports (reporter_id, reported_id, call_id, reason, details) VALUES ($1,$2,$3,$4,$5)`,
		me, other, req.CallID, req.Reason, req.Details); err != nil {
		httpx.Error(w, http.StatusBadRequest, "bad_request", "unknown user")
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
