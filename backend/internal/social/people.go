package social

import (
	"context"
	"errors"
	"net/http"
	"sort"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/places"
	"github.com/pavanyewale/manmokale/backend/internal/topics"
)

// ErrPrivate: the profile is neither public nor a friend's.
var ErrPrivate = errors.New("profile_private")

// ErrBadCursor: a People cursor that isn't one we gave out.
var ErrBadCursor = errors.New("bad_cursor")

// Person is a profile as others see it: in the People directory (public
// profiles) and on the profile page (public, or a friend's).
type Person struct {
	ID          string   `json:"id"`
	DisplayName string   `json:"display_name"`
	Gender      string   `json:"gender"`
	Age         int      `json:"age"`
	AvatarURL   string   `json:"avatar_url,omitempty"`
	Languages   []string `json:"languages"`
	// What they like to talk about (config ids).
	Topics []string `json:"topics"`
	// Their city, with state and country (nil = not picked).
	City          *places.Place `json:"city"`
	Bio           string        `json:"bio"`
	RatePerMinute int64         `json:"rate_per_minute"`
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
		       u.rate_per_minute, u.video_calls, u.video_rate_per_minute, u.friend_calls, u.public_profile, u.topics, u.city_id,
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
		var cityID *int
		if err := rows.Scan(&p.ID, &p.DisplayName, &p.Gender, &birth, &avatar, &p.Bio, &p.RatePerMinute, &p.VideoCalls, &p.VideoRatePerMinute, &open,
			&p.Public, &p.Topics, &cityID, &p.Languages, &p.Friend, &p.Stories, &p.Unseen, &p.JoinedAt); err != nil {
			return nil, err
		}
		if birth > 0 {
			p.Age = year - birth
		}
		if cityID != nil {
			p.City = s.Users.Places.Place(*cityID)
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

// maxPeople caps how far People can be paged.
const maxPeople = 5000

// People returns one page of public profiles, the ones you can call now
// first and, among those, the ones sharing more of my topics, from cursor
// ("" = the start). next is the cursor of the page after,
// "" at the end.
//
// The order comes from live presence, which the database doesn't hold: a
// light query lists who may be shown, they are ranked in memory, and only
// this page gets the full profile query. Presence can change between pages,
// so a later page may repeat or skip someone; the app drops repeats.
func (s *Service) People(ctx context.Context, me, cursor string) (page []Person, next string, err error) {
	from := 0
	if cursor != "" {
		if from, err = strconv.Atoi(cursor); err != nil || from < 0 {
			return nil, "", ErrBadCursor
		}
	}
	size := s.Limits.Get().PeoplePageSize
	if size <= 0 {
		size = 20
	}
	mine, err := s.myTopics(ctx, me)
	if err != nil {
		return nil, "", err
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT u.id, u.friend_calls, u.topics FROM users u
		WHERE u.status='active' AND u.id <> $1 AND u.display_name <> '' AND u.public_profile
		  AND NOT EXISTS (SELECT 1 FROM blocks b WHERE
		        (b.blocker_id=$1 AND b.blocked_id=u.id) OR (b.blocker_id=u.id AND b.blocked_id=$1))
		ORDER BY u.updated_at DESC, u.id
		LIMIT $2`, me, maxPeople)
	if err != nil {
		return nil, "", err
	}
	type entry struct {
		id     string
		rank   int
		common int
	}
	var all []entry
	for rows.Next() {
		var e entry
		var open bool
		var theirs []string
		if err := rows.Scan(&e.id, &open, &theirs); err != nil {
			rows.Close()
			return nil, "", err
		}
		switch online := s.Notify.IsOnline(e.id); {
		case online && open:
			e.rank = 0 // can call now
		case online:
			e.rank = 1
		default:
			e.rank = 2
		}
		e.common = topics.Common(mine, theirs)
		all = append(all, e)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, "", err
	}
	sort.SliceStable(all, func(i, j int) bool {
		if all[i].rank != all[j].rank {
			return all[i].rank < all[j].rank
		}
		return all[i].common > all[j].common
	})
	if from >= len(all) {
		return []Person{}, "", nil
	}
	to := min(from+size, len(all))
	ids := make([]string, 0, to-from)
	for _, e := range all[from:to] {
		ids = append(ids, e.id)
	}
	people, err := s.persons(ctx, me, "u.id = ANY($2::uuid[])", ids)
	if err != nil {
		return nil, "", err
	}
	byID := make(map[string]Person, len(people))
	for _, p := range people {
		byID[p.ID] = p
	}
	page = make([]Person, 0, len(ids))
	for _, id := range ids {
		if p, ok := byID[id]; ok {
			page = append(page, p)
		}
	}
	// Presence is re-read per profile: keep the page in its live order.
	rank := func(p Person) int {
		switch {
		case p.Available:
			return 0
		case p.Online:
			return 1
		}
		return 2
	}
	sort.SliceStable(page, func(i, j int) bool {
		if ri, rj := rank(page[i]), rank(page[j]); ri != rj {
			return ri < rj
		}
		return topics.Common(mine, page[i].Topics) > topics.Common(mine, page[j].Topics)
	})
	if to < len(all) {
		next = strconv.Itoa(to)
	}
	return page, next, nil
}

// myTopics reads the topics me picked.
func (s *Service) myTopics(ctx context.Context, me string) ([]string, error) {
	var t []string
	err := s.Pool.QueryRow(ctx, `SELECT topics FROM users WHERE id=$1`, me).Scan(&t)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	return t, err
}

// suggestMax caps "Suggested for you".
const suggestMax = 20

// Suggested lists public profiles that share my topics: most shared first,
// then the ones I can call now. Empty when I picked none.
func (s *Service) Suggested(ctx context.Context, me string) ([]Person, error) {
	mine, err := s.myTopics(ctx, me)
	if err != nil || len(mine) == 0 {
		return []Person{}, err
	}
	out, err := s.persons(ctx, me, "u.public_profile AND u.topics && $2::text[]", mine)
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
	sort.SliceStable(out, func(i, j int) bool {
		if ci, cj := topics.Common(mine, out[i].Topics), topics.Common(mine, out[j].Topics); ci != cj {
			return ci > cj
		}
		return rank(out[i]) < rank(out[j])
	})
	if len(out) > suggestMax {
		out = out[:suggestMax]
	}
	return out, nil
}

// NewPeople lists public profiles that signed up lately, newest first.
func (s *Service) NewPeople(ctx context.Context, me string) ([]Person, error) {
	within, max := s.Limits.Get().NewPeopleWithin, s.Limits.Get().NewPeopleMax
	if within <= 0 {
		within = 30 * 24 * time.Hour
	}
	if max <= 0 {
		max = 10
	}
	out, err := s.persons(ctx, me, "u.public_profile AND u.created_at > $2", time.Now().Add(-within))
	if err != nil {
		return nil, err
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].JoinedAt.After(out[j].JoinedAt) })
	if len(out) > max {
		out = out[:max]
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

// People: GET /v1/people?cursor=<next from the last page>
func (h *Handler) People(w http.ResponseWriter, r *http.Request) {
	out, next, err := h.Svc.People(r.Context(), httpx.UserID(r.Context()), r.URL.Query().Get("cursor"))
	if err != nil {
		h.fail(w, r, err)
		return
	}
	resp := map[string]any{"people": out}
	if next != "" {
		resp["next"] = next
	}
	httpx.JSON(w, http.StatusOK, resp)
}

// Suggested: GET /v1/people/suggested
func (h *Handler) Suggested(w http.ResponseWriter, r *http.Request) {
	out, err := h.Svc.Suggested(r.Context(), httpx.UserID(r.Context()))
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
