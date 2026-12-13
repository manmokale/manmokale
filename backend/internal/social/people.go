package social

import (
	"context"
	"net/http"
	"sort"
	"time"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

// Person is a public profile in the People directory: anyone can see it and
// call them (at their rate) while they are taking calls.
type Person struct {
	ID            string   `json:"id"`
	DisplayName   string   `json:"display_name"`
	Gender        string   `json:"gender"`
	Age           int      `json:"age"`
	AvatarURL     string   `json:"avatar_url,omitempty"`
	Languages     []string `json:"languages"`
	Bio           string   `json:"bio"`
	RatePerMinute int64    `json:"rate_per_minute"`
	Online        bool     `json:"online"`
	// Online and taking calls right now (they may still be busy on one).
	Available bool `json:"available"`
	Friend    bool `json:"friend"`
}

// People lists public profiles, the ones you can call now first.
func (s *Service) People(ctx context.Context, me string) ([]Person, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT u.id, u.display_name, COALESCE(u.gender, ''), COALESCE(u.birth_year, 0), u.avatar_key, u.bio,
		       u.rate_per_minute, u.friend_calls,
		       COALESCE(array_agg(l.lang_code ORDER BY l.position) FILTER (WHERE l.lang_code IS NOT NULL), '{}'),
		       EXISTS (SELECT 1 FROM friendships f WHERE f.status='accepted' AND
		               ((f.user_a=$1 AND f.user_b=u.id) OR (f.user_b=$1 AND f.user_a=u.id)))
		FROM users u LEFT JOIN user_languages l ON l.user_id = u.id
		WHERE u.public_profile AND u.status='active' AND u.id <> $1 AND u.display_name <> ''
		  AND NOT EXISTS (SELECT 1 FROM blocks b WHERE
		        (b.blocker_id=$1 AND b.blocked_id=u.id) OR (b.blocker_id=u.id AND b.blocked_id=$1))
		GROUP BY u.id
		ORDER BY u.updated_at DESC
		LIMIT 500`, me)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Person{}
	year := time.Now().Year()
	for rows.Next() {
		var p Person
		var avatar *string
		var birth int
		var open bool
		if err := rows.Scan(&p.ID, &p.DisplayName, &p.Gender, &birth, &avatar, &p.Bio, &p.RatePerMinute, &open,
			&p.Languages, &p.Friend); err != nil {
			return nil, err
		}
		if birth > 0 {
			p.Age = year - birth
		}
		if avatar != nil && *avatar != "" && s.Users.AvatarBase != "" {
			p.AvatarURL = s.Users.AvatarBase + *avatar
		}
		p.Online = s.Notify.IsOnline(p.ID)
		p.Available = p.Online && open
		out = append(out, p)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	rank := func(p Person) int {
		switch {
		case p.Available:
			return 0
		case p.Online:
			return 1
		}
		return 2
	}
	sort.SliceStable(out, func(i, j int) bool { return rank(out[i]) < rank(out[j]) })
	return out, nil
}

// IsPublic reports whether uid lists their profile for anyone to call.
func (s *Service) IsPublic(ctx context.Context, uid string) (bool, error) {
	var on bool
	err := s.Pool.QueryRow(ctx, `SELECT public_profile AND status='active' FROM users WHERE id=$1`, uid).Scan(&on)
	return on, err
}

// People: GET /v1/people
func (h *Handler) People(w http.ResponseWriter, r *http.Request) {
	out, err := h.Svc.People(r.Context(), httpx.UserID(r.Context()))
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"people": out})
}
