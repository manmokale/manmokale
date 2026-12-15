package social

import (
	"context"
	"errors"
	"net/http"
	"sort"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

// ErrPrivate: the profile is neither public nor a friend's.
var ErrPrivate = errors.New("profile_private")

// Person is a profile as others see it: in the People directory (public
// profiles) and on the profile page (public, or a friend's).
type Person struct {
	ID            string   `json:"id"`
	DisplayName   string   `json:"display_name"`
	Gender        string   `json:"gender"`
	Age           int      `json:"age"`
	AvatarURL     string   `json:"avatar_url,omitempty"`
	Languages     []string `json:"languages"`
	Bio           string   `json:"bio"`
	RatePerMinute int64    `json:"rate_per_minute"`
	// Video calls: whether they take them, and their own rate.
	VideoCalls         bool  `json:"video_calls"`
	VideoRatePerMinute int64 `json:"video_rate_per_minute"`
	Online             bool  `json:"online"`
	// Online and taking calls right now (they may still be busy on one).
	Available bool `json:"available"`
	Friend    bool `json:"friend"`
	Public    bool `json:"public"`
	// Their live stories, and whether any is new to me (the ring).
	Stories int  `json:"stories"`
	Unseen  bool `json:"unseen_stories"`
	// When they signed up.
	JoinedAt time.Time `json:"joined_at"`
}

// persons runs the shared profile query for viewer me; where narrows it
// ($1 = me, further arguments from args).
func (s *Service) persons(ctx context.Context, me, where string, args ...any) ([]Person, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT u.id, u.display_name, COALESCE(u.gender, ''), COALESCE(u.birth_year, 0), u.avatar_key, u.bio,
		       u.rate_per_minute, u.video_calls, u.video_rate_per_minute, u.friend_calls, u.public_profile,
		       COALESCE(array_agg(l.lang_code ORDER BY l.position) FILTER (WHERE l.lang_code IS NOT NULL), '{}'),
		       EXISTS (SELECT 1 FROM friendships f WHERE f.status='accepted' AND
		               ((f.user_a=$1 AND f.user_b=u.id) OR (f.user_b=$1 AND f.user_a=u.id))),
		       (SELECT count(*) FROM stories st WHERE st.user_id=u.id AND st.expires_at > now()),
		       EXISTS (SELECT 1 FROM stories st WHERE st.user_id=u.id AND st.expires_at > now()
		               AND NOT EXISTS (SELECT 1 FROM story_views v WHERE v.story_id=st.id AND v.viewer_id=$1)),
		       u.created_at
		FROM users u LEFT JOIN user_languages l ON l.user_id = u.id
		WHERE u.status='active' AND u.id <> $1 AND u.display_name <> ''
		  AND NOT EXISTS (SELECT 1 FROM blocks b WHERE
		        (b.blocker_id=$1 AND b.blocked_id=u.id) OR (b.blocker_id=u.id AND b.blocked_id=$1))
		  AND `+where+`
		GROUP BY u.id
		ORDER BY u.updated_at DESC
		LIMIT 500`, append([]any{me}, args...)...)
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
		if err := rows.Scan(&p.ID, &p.DisplayName, &p.Gender, &birth, &avatar, &p.Bio, &p.RatePerMinute, &p.VideoCalls, &p.VideoRatePerMinute, &open,
			&p.Public, &p.Languages, &p.Friend, &p.Stories, &p.Unseen, &p.JoinedAt); err != nil {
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
	return out, rows.Err()
}

// People lists public profiles, the ones you can call now first.
func (s *Service) People(ctx context.Context, me string) ([]Person, error) {
	out, err := s.persons(ctx, me, "u.public_profile")
	if err != nil {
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

// Recently joined: how far back, and how many at most.
const (
	newPeopleWindow = "30 days"
	newPeopleMax    = 20
)

// NewPeople lists public profiles that signed up lately, newest first.
func (s *Service) NewPeople(ctx context.Context, me string) ([]Person, error) {
	out, err := s.persons(ctx, me, "u.public_profile AND u.created_at > now() - interval '"+newPeopleWindow+"'")
	if err != nil {
		return nil, err
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].JoinedAt.After(out[j].JoinedAt) })
	if len(out) > newPeopleMax {
		out = out[:newPeopleMax]
	}
	return out, nil
}

// Person returns id's profile if me may see it: it is public, or they are
// friends. ErrPrivate otherwise (also when blocked or unknown).
func (s *Service) Person(ctx context.Context, me, id string) (*Person, error) {
	out, err := s.persons(ctx, me, "u.id = $2", id)
	if err != nil {
		return nil, err
	}
	if len(out) == 0 || (!out[0].Public && !out[0].Friend) {
		return nil, ErrPrivate
	}
	return &out[0], nil
}

// canSee reports whether me may see owner's profile and stories.
func (s *Service) canSee(ctx context.Context, me, owner string) (bool, error) {
	if me == owner {
		return true, nil
	}
	_, err := s.Person(ctx, me, owner)
	if errors.Is(err, ErrPrivate) {
		return false, nil
	}
	return err == nil, err
}

// IsPublic reports whether uid lists their profile for anyone to call.
func (s *Service) IsPublic(ctx context.Context, uid string) (bool, error) {
	var on bool
	err := s.Pool.QueryRow(ctx, `SELECT public_profile AND status='active' FROM users WHERE id=$1`, uid).Scan(&on)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, nil
	}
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

// NewPeople: GET /v1/people/new
func (h *Handler) NewPeople(w http.ResponseWriter, r *http.Request) {
	out, err := h.Svc.NewPeople(r.Context(), httpx.UserID(r.Context()))
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"people": out})
}

// Profile: GET /v1/users/{id}/profile: the profile and live stories.
func (h *Handler) Profile(w http.ResponseWriter, r *http.Request) {
	me, id := ids(r)
	p, err := h.Svc.Person(r.Context(), me, id)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	stories, err := h.Svc.Stories(r.Context(), me, id)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	st, err := h.Svc.Status(r.Context(), me, id)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"profile": p, "stories": stories, "friend_status": st})
}
