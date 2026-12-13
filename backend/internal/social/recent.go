package social

import (
	"context"
	"net/http"
	"time"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

// MaxRecent is how many people the recent-calls row shows.
const MaxRecent = 12

// RecentCall is someone I talked to lately: their profile (only name and
// photo when it is private to me), when we last talked and for how long.
type RecentCall struct {
	Person  Person    `json:"person"`
	At      time.Time `json:"at"`
	Seconds int       `json:"seconds"`
	// CanView: their profile page is open to me (public, or a friend).
	CanView bool `json:"can_view"`
}

// RecentCalls lists the people me talked to, latest first, one entry each.
// Blocked people (either way) are left out by the profile query.
func (s *Service) RecentCalls(ctx context.Context, me string) ([]RecentCall, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT peer, max(at), (array_agg(secs ORDER BY at DESC))[1]
		FROM (SELECT CASE WHEN caller_id=$1 THEN callee_id ELSE caller_id END AS peer,
		             COALESCE(ended_at, matched_at) AS at, duration_seconds AS secs
		      FROM calls
		      WHERE (caller_id=$1 OR callee_id=$1) AND status='ended' AND duration_seconds > 0) c
		GROUP BY peer
		ORDER BY max(at) DESC
		LIMIT $2`, me, MaxRecent)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var order []RecentCall
	var ids []string
	for rows.Next() {
		var rc RecentCall
		if err := rows.Scan(&rc.Person.ID, &rc.At, &rc.Seconds); err != nil {
			return nil, err
		}
		order = append(order, rc)
		ids = append(ids, rc.Person.ID)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	out := []RecentCall{}
	if len(ids) == 0 {
		return out, nil
	}
	people, err := s.persons(ctx, me, "u.id = ANY($2::uuid[])", ids)
	if err != nil {
		return nil, err
	}
	byID := make(map[string]Person, len(people))
	for _, p := range people {
		byID[p.ID] = p
	}
	for _, rc := range order {
		p, ok := byID[rc.Person.ID]
		if !ok {
			continue // blocked, deleted or never named
		}
		rc.CanView = p.Public || p.Friend
		if !rc.CanView {
			// A stranger from an anonymous call: only what the call showed.
			p = Person{ID: p.ID, DisplayName: p.DisplayName, Gender: p.Gender, AvatarURL: p.AvatarURL, Languages: []string{}}
		}
		rc.Person = p
		out = append(out, rc)
	}
	return out, nil
}

// RecentCalls: GET /v1/me/recent-calls
func (h *Handler) RecentCalls(w http.ResponseWriter, r *http.Request) {
	out, err := h.Svc.RecentCalls(r.Context(), httpx.UserID(r.Context()))
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"calls": out})
}
