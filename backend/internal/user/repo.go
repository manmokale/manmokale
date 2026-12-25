// Package user stores the minimal profile needed for matching.
package user

import (
	"context"
	"errors"
	"math"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pavanyewale/manmokale/backend/internal/places"
)

var ErrNotFound = errors.New("user not found")

type Profile struct {
	ID          string   `json:"id"`
	Phone       string   `json:"phone"`
	DisplayName string   `json:"display_name"`
	Gender      string   `json:"gender"`
	BirthYear   int      `json:"birth_year"`
	UILanguage  string   `json:"ui_language"`
	Languages   []string `json:"languages"`
	// Topics I like to talk about (config ids).
	Topics []string `json:"topics"`
	// My city, with its state and country (nil = not picked yet).
	City            *places.Place `json:"city"`
	HasLocation     bool          `json:"has_location"`
	Status          string        `json:"status"`
	ProfileComplete bool          `json:"profile_complete"`
	AvatarURL       string        `json:"avatar_url,omitempty"`
	// Paid talk: listed for anyone to call, the rate callers pay, and an intro.
	PublicProfile bool   `json:"public_profile"`
	RatePerMinute int64  `json:"rate_per_minute"`
	Bio           string `json:"bio"`
	// Video calls: whether I take them, and their own rate.
	VideoCalls         bool  `json:"video_calls"`
	VideoRatePerMinute int64 `json:"video_rate_per_minute"`
	// Terms: the version I accepted, the current one, and whether that's it.
	TermsVersion  int  `json:"terms_version"`
	TermsCurrent  int  `json:"terms_current"`
	TermsAccepted bool `json:"terms_accepted"`
}

// MatchProfile is the server's view of a user when they ask for a match.
type MatchProfile struct {
	ID        string
	Gender    string
	Status    string
	Languages []string
	Lat, Lng  *float64
	Blocked   map[string]struct{} // blocked by or blocking this user
}

type PublicProfile struct {
	ID          string `json:"id"`
	DisplayName string `json:"display_name"`
	Gender      string `json:"gender"`
	AvatarURL   string `json:"avatar_url,omitempty"`
	// What calling them directly costs per minute (0 = free).
	RatePerMinute int64 `json:"rate_per_minute"`
	// Whether they take video calls, and what a video minute costs.
	VideoCalls         bool  `json:"video_calls"`
	VideoRatePerMinute int64 `json:"video_rate_per_minute"`
}

type Stats struct {
	TotalSeconds       int64      `json:"total_seconds"`
	CallsCount         int        `json:"calls_count"`
	LongCallsCount     int        `json:"long_calls_count"`
	LongestCallSeconds int        `json:"longest_call_seconds"`
	EarnerEligibleAt   *time.Time `json:"earner_eligible_at"`
}

type Repo struct {
	Pool *pgxpool.Pool
	// AvatarBase turns a stored object key into a public URL ("" = no avatars).
	AvatarBase string
	// TermsVersion is the current terms and conditions version.
	TermsVersion func() int
	// Places spells out city ids.
	Places *places.Data
}

func (r *Repo) avatarURL(key *string) string {
	if key == nil || *key == "" || r.AvatarBase == "" {
		return ""
	}
	return r.AvatarBase + *key
}

// SetAvatar records a new picture key (nil clears it) and returns the old key.
func (r *Repo) SetAvatar(ctx context.Context, id string, key *string) (string, error) {
	var old *string
	err := r.Pool.QueryRow(ctx, `
		UPDATE users u SET avatar_key = $2, updated_at = now()
		FROM (SELECT avatar_key FROM users WHERE id = $1 FOR UPDATE) prev
		WHERE u.id = $1 RETURNING prev.avatar_key`, id, key).Scan(&old)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrNotFound
	}
	if err != nil || old == nil {
		return "", err
	}
	return *old, nil
}

func (r *Repo) FindOrCreateByPhone(ctx context.Context, phone string) (string, bool, error) {
	var id string
	var created bool
	err := r.Pool.QueryRow(ctx, `
		INSERT INTO users (phone) VALUES ($1)
		ON CONFLICT (phone) DO UPDATE SET updated_at = users.updated_at
		RETURNING id, (xmax = 0)`, phone).Scan(&id, &created)
	return id, created, err
}

// FindOrCreateByGoogle logs in by Google account ID, creating the user on
// first sign-in. The email is kept up to date (Google may change it).
func (r *Repo) FindOrCreateByGoogle(ctx context.Context, sub, email string) (string, bool, error) {
	var id string
	var created bool
	err := r.Pool.QueryRow(ctx, `
		INSERT INTO users (google_sub, email) VALUES ($1, NULLIF($2, ''))
		ON CONFLICT (google_sub) DO UPDATE SET email = COALESCE(NULLIF($2, ''), users.email)
		RETURNING id, (xmax = 0)`, sub, email).Scan(&id, &created)
	return id, created, err
}

func (r *Repo) Me(ctx context.Context, id string) (any, error) { return r.Profile(ctx, id) }

func (r *Repo) Profile(ctx context.Context, id string) (*Profile, error) {
	var p Profile
	var gender, avatar *string
	var birth, cityID *int
	err := r.Pool.QueryRow(ctx, `
		SELECT u.id, COALESCE(u.phone, ''), u.display_name, u.gender, u.birth_year, u.ui_language, u.lat IS NOT NULL, u.status, u.avatar_key,
		       u.public_profile, u.rate_per_minute, u.bio, u.video_calls, u.video_rate_per_minute, u.terms_version, u.topics, u.city_id,
		       COALESCE(array_agg(l.lang_code ORDER BY l.position) FILTER (WHERE l.lang_code IS NOT NULL), '{}')
		FROM users u LEFT JOIN user_languages l ON l.user_id = u.id
		WHERE u.id = $1 GROUP BY u.id`, id).
		Scan(&p.ID, &p.Phone, &p.DisplayName, &gender, &birth, &p.UILanguage, &p.HasLocation, &p.Status, &avatar,
			&p.PublicProfile, &p.RatePerMinute, &p.Bio, &p.VideoCalls, &p.VideoRatePerMinute, &p.TermsVersion, &p.Topics, &cityID, &p.Languages)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	if gender != nil {
		p.Gender = *gender
	}
	if birth != nil {
		p.BirthYear = *birth
	}
	p.ProfileComplete = p.DisplayName != "" && p.Gender != "" && p.BirthYear > 0 && len(p.Languages) > 0
	p.AvatarURL = r.avatarURL(avatar)
	if cityID != nil {
		p.City = r.Places.Place(*cityID)
	}
	p.TermsCurrent = r.TermsVersion()
	p.TermsAccepted = p.TermsVersion >= r.TermsVersion()
	return &p, nil
}

// AcceptTerms records that id accepted terms version v (never goes back).
func (r *Repo) AcceptTerms(ctx context.Context, id string, v int) error {
	_, err := r.Pool.Exec(ctx, `
		UPDATE users SET terms_version = $2, terms_accepted_at = now()
		WHERE id = $1 AND terms_version < $2`, id, v)
	return err
}

type ProfileUpdate struct {
	DisplayName string
	Gender      string
	BirthYear   int
	UILanguage  string
	Languages   []string
	// CityID: nil keeps the city as it is.
	CityID *int
}

func (r *Repo) UpdateProfile(ctx context.Context, id string, u ProfileUpdate) error {
	return pgx.BeginFunc(ctx, r.Pool, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `UPDATE users SET display_name=$2, gender=$3, birth_year=$4, ui_language=$5, updated_at=now() WHERE id=$1`,
			id, u.DisplayName, u.Gender, u.BirthYear, u.UILanguage); err != nil {
			return err
		}
		if u.CityID != nil {
			if _, err := tx.Exec(ctx, `UPDATE users SET city_id=$2 WHERE id=$1`, id, *u.CityID); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(ctx, `DELETE FROM user_languages WHERE user_id=$1`, id); err != nil {
			return err
		}
		for i, l := range u.Languages {
			if _, err := tx.Exec(ctx, `INSERT INTO user_languages (user_id, lang_code, position) VALUES ($1,$2,$3)`, id, l, i); err != nil {
				return err
			}
		}
		return nil
	})
}

// Coords is id's rounded location, if they shared one.
func (r *Repo) Coords(ctx context.Context, id string) (lat, lng *float64, err error) {
	err = r.Pool.QueryRow(ctx, `SELECT lat, lng FROM users WHERE id=$1`, id).Scan(&lat, &lng)
	return lat, lng, err
}

// SetTopics replaces the topics id likes to talk about.
func (r *Repo) SetTopics(ctx context.Context, id string, topics []string) error {
	_, err := r.Pool.Exec(ctx, `UPDATE users SET topics=$2, updated_at=now() WHERE id=$1`, id, topics)
	return err
}

// UpdateLocation stores a rounded coordinate: enough for "nearby", not a home address.
func (r *Repo) UpdateLocation(ctx context.Context, id string, lat, lng float64, decimals int) error {
	p := math.Pow(10, float64(decimals))
	lat, lng = math.Round(lat*p)/p, math.Round(lng*p)/p
	_, err := r.Pool.Exec(ctx, `UPDATE users SET lat=$2, lng=$3, location_updated_at=now() WHERE id=$1`, id, lat, lng)
	return err
}

func (r *Repo) MatchProfile(ctx context.Context, id string) (*MatchProfile, error) {
	m := MatchProfile{ID: id, Blocked: map[string]struct{}{}}
	var gender *string
	err := r.Pool.QueryRow(ctx, `
		SELECT u.gender, u.status, u.lat, u.lng,
		       COALESCE(array_agg(l.lang_code ORDER BY l.position) FILTER (WHERE l.lang_code IS NOT NULL), '{}')
		FROM users u LEFT JOIN user_languages l ON l.user_id = u.id
		WHERE u.id=$1 GROUP BY u.id`, id).Scan(&gender, &m.Status, &m.Lat, &m.Lng, &m.Languages)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	if gender != nil {
		m.Gender = *gender
	}
	rows, err := r.Pool.Query(ctx, `
		SELECT blocked_id FROM blocks WHERE blocker_id=$1
		UNION SELECT blocker_id FROM blocks WHERE blocked_id=$1`, id)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var b string
		if err := rows.Scan(&b); err != nil {
			return nil, err
		}
		m.Blocked[b] = struct{}{}
	}
	return &m, rows.Err()
}

func (r *Repo) Public(ctx context.Context, id string) (*PublicProfile, error) {
	var p PublicProfile
	var gender, avatar *string
	err := r.Pool.QueryRow(ctx, `
		SELECT id, display_name, gender, avatar_key, rate_per_minute, video_calls, video_rate_per_minute
		FROM users WHERE id=$1`, id).
		Scan(&p.ID, &p.DisplayName, &gender, &avatar, &p.RatePerMinute, &p.VideoCalls, &p.VideoRatePerMinute)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	if gender != nil {
		p.Gender = *gender
	}
	p.AvatarURL = r.avatarURL(avatar)
	return &p, err
}

// Languages returns the languages id speaks, in their order.
func (r *Repo) Languages(ctx context.Context, id string) ([]string, error) {
	rows, err := r.Pool.Query(ctx, `SELECT lang_code FROM user_languages WHERE user_id=$1 ORDER BY position`, id)
	if err != nil {
		return nil, err
	}
	out := []string{}
	for rows.Next() {
		var c string
		if err := rows.Scan(&c); err != nil {
			rows.Close()
			return nil, err
		}
		out = append(out, c)
	}
	rows.Close()
	return out, rows.Err()
}

// GiftTotals: gifts received in calls and what they paid out (after the
// platform cut; pending gifts are paid when their call ends).
func (r *Repo) GiftTotals(ctx context.Context, id string) (received int, earned int64, err error) {
	err = r.Pool.QueryRow(ctx, `
		SELECT count(*), COALESCE(sum(net) FILTER (WHERE status='settled'), 0)
		FROM gifts WHERE to_user=$1`, id).Scan(&received, &earned)
	return received, earned, err
}

func (r *Repo) Stats(ctx context.Context, id string) (*Stats, error) {
	var s Stats
	err := r.Pool.QueryRow(ctx, `
		SELECT total_seconds, calls_count, long_calls_count, longest_call_seconds, earner_eligible_at
		FROM user_talk_stats WHERE user_id=$1`, id).
		Scan(&s.TotalSeconds, &s.CallsCount, &s.LongCallsCount, &s.LongestCallSeconds, &s.EarnerEligibleAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return &s, nil
	}
	return &s, err
}

// Talk is how someone takes paid calls.
type Talk struct {
	Public bool
	Rate   int64
	Bio    string
	// nil keeps the current value (older apps don't send them).
	VideoCalls *bool
	VideoRate  *int64
}

func (r *Repo) SetTalk(ctx context.Context, id string, t Talk) error {
	_, err := r.Pool.Exec(ctx, `
		UPDATE users SET public_profile=$2, rate_per_minute=$3, bio=$4,
		       video_calls=COALESCE($5, video_calls), video_rate_per_minute=COALESCE($6, video_rate_per_minute),
		       updated_at=now()
		WHERE id=$1`,
		id, t.Public, t.Rate, t.Bio, t.VideoCalls, t.VideoRate)
	return err
}

// TalkTotals: minutes of paid talk earned and what they paid out.
func (r *Repo) TalkTotals(ctx context.Context, id string) (minutes int, earned int64, err error) {
	err = r.Pool.QueryRow(ctx, `
		SELECT count(*), COALESCE(sum(amount), 0) FROM ledger_entries WHERE user_id=$1 AND kind='talk_earning'`, id).
		Scan(&minutes, &earned)
	return minutes, earned, err
}

// Receiver is a profile that takes calls from anyone: public, taking calls,
// active and finished. Find someone offers them to searchers.
type Receiver struct {
	ID        string
	Gender    string
	Languages []string
	Lat, Lng  *float64
	Rate      int64 // voice, per minute
}

// Receivers returns those of ids who are ready to receive calls from anyone.
func (r *Repo) Receivers(ctx context.Context, ids []string) ([]Receiver, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	rows, err := r.Pool.Query(ctx, `
		SELECT u.id, u.gender, u.lat, u.lng, u.rate_per_minute,
		       array_agg(l.lang_code ORDER BY l.position)
		FROM users u JOIN user_languages l ON l.user_id = u.id
		WHERE u.id = ANY($1::uuid[]) AND u.public_profile AND u.friend_calls
		  AND u.status = 'active' AND u.display_name <> '' AND u.gender IS NOT NULL
		GROUP BY u.id`, ids)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Receiver
	for rows.Next() {
		var x Receiver
		if err := rows.Scan(&x.ID, &x.Gender, &x.Lat, &x.Lng, &x.Rate, &x.Languages); err != nil {
			return nil, err
		}
		out = append(out, x)
	}
	return out, rows.Err()
}
