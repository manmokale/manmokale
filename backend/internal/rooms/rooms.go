// Package rooms runs live audio and video rooms: anyone hosts one, others
// join to listen, and the host (and any co-hosts the host names) lets
// listeners speak, on mic and camera. Entry is free, a one-time fee or a
// per-minute fee; the host earns it minus the cut. Audio and video go through
// LiveKit; this package decides who may be in which room and as what, and
// keeps LiveKit in step.
package rooms

import (
	"context"
	"errors"
	"fmt"
	"github.com/pavanyewale/manmokale/backend/internal/live"
	"log/slog"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pavanyewale/manmokale/backend/internal/wallet"
)

// Roles in a room.
const (
	RoleHost     = "host"   // started the room; earns its fees
	RoleCohost   = "cohost" // runs it with the host
	RoleSpeaker  = "speaker"
	RoleListener = "listener"
)

// Who can join.
const (
	AccessOpen     = "open"     // anyone
	AccessApproval = "approval" // people ask; a host or co-host lets them in
)

// Fee kinds.
const (
	FeeFree   = "free"
	FeeOnce   = "once"
	FeeMinute = "minute"
)

var (
	ErrDisabled        = errors.New("rooms_disabled")
	ErrNotFound        = errors.New("room_not_found")
	ErrEnded           = errors.New("room_ended")
	ErrFull            = errors.New("room_full")
	ErrBanned          = errors.New("room_banned")
	ErrFeeChanged      = errors.New("fee_changed")
	ErrAlreadyHosting  = errors.New("already_hosting")
	ErrTooManySpeakers = errors.New("too_many_speakers")
	ErrNotHost         = errors.New("not_host")
	ErrNotMember       = errors.New("not_member")
	ErrBadTitle        = errors.New("bad_title")
	ErrBadPrice        = errors.New("bad_price")
	ErrBadAccess       = errors.New("bad_access")
	ErrNoRequest       = errors.New("no_request")
)

// Config: limits and timings.
type Config struct {
	Enabled     bool          `yaml:"enabled"`
	MaxSpeakers int           `yaml:"max_speakers"` // hosts and co-hosts included
	MaxMembers  int           `yaml:"max_members"`  // in the room at once, the host included
	HostGrace   time.Duration `yaml:"host_grace"`   // hosts may all drop for this long before the room ends
	Tick        time.Duration `yaml:"tick"`         // how often presence and per-minute fees are checked
}

// Normalize fills in defaults and keeps the limits sensible.
func (c *Config) Normalize() {
	c.MaxSpeakers = max(c.MaxSpeakers, 2)
	c.MaxMembers = max(c.MaxMembers, c.MaxSpeakers)
	if c.HostGrace <= 0 {
		c.HostGrace = time.Minute
	}
	if c.Tick <= 0 {
		c.Tick = 5 * time.Second
	}
}

// MaxTitleRunes caps a room's title.
const MaxTitleRunes = 80

// connectGrace: someone who just asked to join counts as in the room this
// long, while their app connects to LiveKit.
const connectGrace = 30 * time.Second

// Notifier pushes realtime events (the WebSocket hub).
type Notifier interface {
	Send(userID string, msg any) bool
}

// Wallet charges room fees and gifts.
type Wallet interface {
	RoomPriceAllowed(kind string, fee int64) bool
	ChargeRoom(ctx context.Context, roomID, payer, host string, amount int64, key string) (int64, error)
	SendChatGift(ctx context.Context, fromID, toID, giftID string, inTx func(pgx.Tx, *wallet.SentGift) error) (*wallet.SentGift, error)
}

type Service struct {
	Pool       *pgxpool.Pool
	LK         *LiveKit
	Wallet     Wallet
	Notify     Notifier
	AvatarBase string // prefix of avatar keys (the public photo store)
	Cfg        *live.Value[Config]
}

// Person is someone in a room, as others see them.
type Person struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	AvatarURL string `json:"avatar_url,omitempty"`
}

// Member is someone in the room now.
type Member struct {
	Person
	Role       string `json:"role"`
	HandRaised bool   `json:"hand_raised,omitempty"`
}

// Room is a room in the list, or (with Members) one being looked at.
type Room struct {
	ID        string    `json:"id"`
	Title     string    `json:"title"`
	FeeKind   string    `json:"fee_kind"`
	Fee       int64     `json:"fee"`
	Access    string    `json:"access"`
	Max       int       `json:"max"` // the most people in it at once
	Status    string    `json:"status"`
	Host      Person    `json:"host"`
	CreatedAt time.Time `json:"created_at"`
	// In the list: how many are in it, and who is speaking (up to a few).
	Count    int      `json:"count"`
	Speakers []Person `json:"speakers,omitempty"`
	// Looked at: everyone in it now, and its gifts: the total and the top
	// gifters (up to 3).
	Members    []Member `json:"members,omitempty"`
	GiftsTotal int64    `json:"gifts_total,omitempty"`
	TopGifters []Person `json:"top_gifters,omitempty"`
	// People asking to join (an approval room), the oldest first: sent to
	// its hosts and co-hosts only.
	Requests []Person `json:"requests,omitempty"`
}

// Joined is what joining returns: the room, how to connect, and (for a paid
// room) where my payment stands.
type Joined struct {
	Room      *Room      `json:"room"`
	URL       string     `json:"url"`
	Token     string     `json:"token"`
	Role      string     `json:"role"`
	Balance   *int64     `json:"balance,omitempty"`
	PaidUntil *time.Time `json:"paid_until,omitempty"` // per-minute rooms
	// An approval room I'm not let into yet: my request is waiting (no URL
	// or token; I'm told with room.approved when I can join).
	Pending bool `json:"pending,omitempty"`
}

func (s *Service) on() error {
	if !s.Cfg.Get().Enabled || s.LK == nil {
		return ErrDisabled
	}
	return nil
}

func (s *Service) avatar(key *string) string {
	if key == nil || *key == "" {
		return ""
	}
	return s.AvatarBase + *key
}

// Create opens a room hosted by me and joins me to it as host.
func (s *Service) Create(ctx context.Context, me, title, feeKind string, fee int64, access string) (*Joined, error) {
	if err := s.on(); err != nil {
		return nil, err
	}
	title = strings.Join(strings.Fields(title), " ")
	if title == "" || utf8.RuneCountInString(title) > MaxTitleRunes {
		return nil, ErrBadTitle
	}
	if feeKind == "" {
		feeKind = FeeFree
	}
	if !s.Wallet.RoomPriceAllowed(feeKind, fee) {
		return nil, ErrBadPrice
	}
	if access == "" {
		access = AccessOpen
	}
	if access != AccessOpen && access != AccessApproval {
		return nil, ErrBadAccess
	}
	var id string
	err := pgx.BeginFunc(ctx, s.Pool, func(tx pgx.Tx) error {
		err := tx.QueryRow(ctx, `
			INSERT INTO rooms (host_id, title, fee_kind, fee, access) VALUES ($1, $2, $3, $4, $5)
			ON CONFLICT (host_id) WHERE status = 'live' DO NOTHING RETURNING id`,
			me, title, feeKind, fee, access).Scan(&id)
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrAlreadyHosting
		}
		if err != nil {
			return err
		}
		_, err = tx.Exec(ctx, `INSERT INTO room_members (room_id, user_id, role) VALUES ($1, $2, 'host')`, id, me)
		return err
	})
	if err != nil {
		return nil, err
	}
	s.leaveOthers(ctx, me, id)
	return s.joined(ctx, id, me, RoleHost, nil, nil)
}

// joined builds the join answer: the room and a LiveKit token for my role.
func (s *Service) joined(ctx context.Context, id, me, role string, bal *int64, paidUntil *time.Time) (*Joined, error) {
	r, err := s.Get(ctx, id)
	if err != nil {
		return nil, err
	}
	var name string
	if err := s.Pool.QueryRow(ctx, `SELECT coalesce(display_name, '') FROM users WHERE id=$1`, me).Scan(&name); err != nil {
		return nil, err
	}
	tok, err := s.LK.JoinToken(id, me, name, speaks(role))
	if err != nil {
		return nil, err
	}
	s.broadcast(ctx, id, me)
	if role != RoleHost && role != RoleCohost {
		r.Requests = nil
	}
	return &Joined{Room: r, URL: s.LK.URL, Token: tok, Role: role, Balance: bal, PaidUntil: paidUntil}, nil
}

// List is the live rooms, the busiest first.
func (s *Service) List(ctx context.Context) ([]Room, error) {
	if err := s.on(); err != nil {
		return nil, err
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT r.id, r.title, r.fee_kind, r.fee, r.access, r.status, r.created_at,
		       h.id, coalesce(h.display_name, ''), h.avatar_key,
		       (SELECT count(*) FROM room_members m WHERE m.room_id=r.id AND m.present)
		FROM rooms r JOIN users h ON h.id = r.host_id
		WHERE r.status = 'live'
		ORDER BY 11 DESC, r.created_at DESC
		LIMIT 100`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Room{}
	for rows.Next() {
		var r Room
		var key *string
		if err := rows.Scan(&r.ID, &r.Title, &r.FeeKind, &r.Fee, &r.Access, &r.Status, &r.CreatedAt,
			&r.Host.ID, &r.Host.Name, &key, &r.Count); err != nil {
			return nil, err
		}
		r.Max = s.Cfg.Get().MaxMembers
		r.Host.AvatarURL = s.avatar(key)
		out = append(out, r)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	// Who is speaking in each (up to 4), for the avatars on the card.
	for i := range out {
		ms, err := s.members(ctx, out[i].ID)
		if err != nil {
			return nil, err
		}
		for _, m := range ms {
			if speaks(m.Role) && len(out[i].Speakers) < 4 {
				out[i].Speakers = append(out[i].Speakers, m.Person)
			}
		}
	}
	return out, nil
}

// Get is one room with everyone in it now.
func (s *Service) Get(ctx context.Context, id string) (*Room, error) {
	if err := s.on(); err != nil {
		return nil, err
	}
	var r Room
	var key *string
	err := s.Pool.QueryRow(ctx, `
		SELECT r.id, r.title, r.fee_kind, r.fee, r.access, r.status, r.created_at,
		       h.id, coalesce(h.display_name, ''), h.avatar_key
		FROM rooms r JOIN users h ON h.id = r.host_id WHERE r.id = $1`, id).
		Scan(&r.ID, &r.Title, &r.FeeKind, &r.Fee, &r.Access, &r.Status, &r.CreatedAt, &r.Host.ID, &r.Host.Name, &key)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	r.Host.AvatarURL = s.avatar(key)
	r.Max = s.Cfg.Get().MaxMembers
	if r.Members, err = s.members(ctx, id); err != nil {
		return nil, err
	}
	if r.Requests, err = s.requests(ctx, id); err != nil {
		return nil, err
	}
	r.Count = len(r.Members)
	if err := s.Pool.QueryRow(ctx, `SELECT coalesce(sum(price), 0) FROM gifts WHERE room_id=$1`, id).
		Scan(&r.GiftsTotal); err != nil {
		return nil, err
	}
	if r.GiftsTotal > 0 {
		gs, err := s.Gifters(ctx, id)
		if err != nil {
			return nil, err
		}
		for _, g := range gs[:min(3, len(gs))] {
			r.TopGifters = append(r.TopGifters, g.Person)
		}
	}
	return &r, nil
}

// members is who is in room id now: the host, co-hosts, speakers, raised
// hands, then listeners, each by when they joined.
func (s *Service) members(ctx context.Context, id string) ([]Member, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT u.id, coalesce(u.display_name, ''), u.avatar_key, m.role, m.hand_raised
		FROM room_members m JOIN users u ON u.id = m.user_id
		WHERE m.room_id = $1 AND m.present
		ORDER BY CASE m.role WHEN 'host' THEN 0 WHEN 'cohost' THEN 1 WHEN 'speaker' THEN 2 ELSE 3 END,
		         m.hand_raised DESC, m.joined_at`, id)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Member{}
	for rows.Next() {
		var m Member
		var key *string
		if err := rows.Scan(&m.ID, &m.Name, &key, &m.Role, &m.HandRaised); err != nil {
			return nil, err
		}
		m.AvatarURL = s.avatar(key)
		out = append(out, m)
	}
	return out, rows.Err()
}

// Join puts me in a room. fee is the fee the app showed me (and I agreed to):
// if the room's fee is different now, nothing is charged (ErrFeeChanged). A
// one-time fee is paid once; a per-minute fee pays the first minute now
// (unless a paid minute is still running), and the rest as each starts.
func (s *Service) Join(ctx context.Context, me, id string, fee int64) (*Joined, error) {
	if err := s.on(); err != nil {
		return nil, err
	}
	var host, kind, status, access string
	var price int64
	err := s.Pool.QueryRow(ctx, `SELECT host_id, fee_kind, fee, status, access FROM rooms WHERE id=$1`, id).
		Scan(&host, &kind, &price, &status, &access)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	if status != "live" {
		return nil, ErrEnded
	}
	if me == host {
		if _, err := s.Pool.Exec(ctx, `UPDATE room_members SET present=true, joined_at=now() WHERE room_id=$1 AND user_id=$2`, id, me); err != nil {
			return nil, err
		}
		return s.joined(ctx, id, me, RoleHost, nil, nil)
	}
	if fee != price {
		return nil, ErrFeeChanged
	}
	var hosting bool
	if err := s.Pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM rooms WHERE host_id=$1 AND status='live')`, me).
		Scan(&hosting); err != nil {
		return nil, err
	}
	if hosting {
		return nil, ErrAlreadyHosting
	}
	// My membership, as it stands (none yet: a listener who hasn't paid).
	role, banned, present, paidOnce, minutes := RoleListener, false, false, false, 0
	var paidUntil *time.Time
	err = s.Pool.QueryRow(ctx, `
		SELECT role, banned, present, paid_once, minutes, paid_until FROM room_members WHERE room_id=$1 AND user_id=$2`, id, me).
		Scan(&role, &banned, &present, &paidOnce, &minutes, &paidUntil)
	approved := err == nil // been let in before (or approved since)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	if banned {
		return nil, ErrBanned
	}
	if access == AccessApproval && !approved {
		return s.request(ctx, me, id)
	}
	if !present {
		var n int
		if err := s.Pool.QueryRow(ctx, `SELECT count(*) FROM room_members WHERE room_id=$1 AND present`, id).Scan(&n); err != nil {
			return nil, err
		}
		if n >= s.Cfg.Get().MaxMembers {
			return nil, ErrFull
		}
	}
	var bal *int64
	now := time.Now()
	if role == RoleCohost {
		kind = FeeFree // co-hosts run the room: they don't pay to be in it
	}
	switch kind {
	case FeeOnce:
		if !paidOnce {
			b, err := s.Wallet.ChargeRoom(ctx, id, me, host, price, fmt.Sprintf("room:%s:%s:once", id, me))
			if err != nil {
				return nil, err
			}
			bal, paidOnce = &b, true
		}
	case FeeMinute:
		if paidUntil == nil || !paidUntil.After(now) {
			minutes++
			b, err := s.Wallet.ChargeRoom(ctx, id, me, host, price, fmt.Sprintf("room:%s:%s:min:%d", id, me, minutes))
			if err != nil {
				return nil, err
			}
			until := now.Add(time.Minute)
			bal, paidUntil = &b, &until
		}
	}
	if _, err := s.Pool.Exec(ctx, `
		INSERT INTO room_members (room_id, user_id, role, present, joined_at, paid_once, minutes, paid_until)
		VALUES ($1, $2, 'listener', true, now(), $3, $4, $5)
		ON CONFLICT (room_id, user_id) DO UPDATE SET present=true, joined_at=now(),
		    paid_once=EXCLUDED.paid_once, minutes=EXCLUDED.minutes, paid_until=EXCLUDED.paid_until`,
		id, me, paidOnce, minutes, paidUntil); err != nil {
		return nil, err
	}
	s.leaveOthers(ctx, me, id)
	return s.joined(ctx, id, me, role, bal, paidUntil)
}

// leaveOthers takes me out of any other room I'm in (one room at a time).
func (s *Service) leaveOthers(ctx context.Context, me, keep string) {
	rows, err := s.Pool.Query(ctx, `
		UPDATE room_members SET present=false, hand_raised=false
		WHERE user_id=$1 AND room_id<>$2 AND present AND role<>'host' RETURNING room_id`, me, keep)
	if err != nil {
		slog.Warn("rooms: leave others", "err", err)
		return
	}
	var ids []string
	for rows.Next() {
		var r string
		if rows.Scan(&r) == nil {
			ids = append(ids, r)
		}
	}
	rows.Close()
	for _, r := range ids {
		_ = s.LK.Remove(ctx, r, me)
		s.broadcast(ctx, r, "")
	}
}

// Leave takes me out of a room. The last host or co-host leaving ends it.
func (s *Service) Leave(ctx context.Context, me, id string) error {
	if err := s.on(); err != nil {
		return err
	}
	// Still waiting to be let in: leaving takes the request back.
	if tag, err := s.Pool.Exec(ctx, `DELETE FROM room_requests WHERE room_id=$1 AND user_id=$2`, id, me); err != nil {
		return err
	} else if tag.RowsAffected() > 0 {
		s.broadcast(ctx, id, "")
		return nil
	}
	var role string
	err := s.Pool.QueryRow(ctx, `
		UPDATE room_members SET present=false, hand_raised=false WHERE room_id=$1 AND user_id=$2 RETURNING role`, id, me).
		Scan(&role)
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrNotMember
	}
	if err != nil {
		return err
	}
	if role == RoleHost || role == RoleCohost {
		var others bool
		if err := s.Pool.QueryRow(ctx, `
			SELECT EXISTS (SELECT 1 FROM room_members WHERE room_id=$1 AND present AND role IN ('host','cohost'))`, id).
			Scan(&others); err != nil {
			return err
		}
		if !others {
			return s.end(ctx, id, "host_left")
		}
	}
	_ = s.LK.Remove(ctx, id, me)
	s.broadcast(ctx, id, "")
	return nil
}

// End: a host or co-host closes the room.
func (s *Service) End(ctx context.Context, me, id string) error {
	if err := s.on(); err != nil {
		return err
	}
	if _, err := s.requireManager(ctx, me, id); err != nil {
		return err
	}
	return s.end(ctx, id, "host_ended")
}

// AdminEnd: an admin closes the room.
func (s *Service) AdminEnd(ctx context.Context, id string) error {
	if err := s.on(); err != nil {
		return err
	}
	return s.end(ctx, id, "admin_ended")
}

// end closes room id for everyone in it, once.
func (s *Service) end(ctx context.Context, id, reason string) error {
	tag, err := s.Pool.Exec(ctx, `UPDATE rooms SET status='ended', ended_at=now() WHERE id=$1 AND status='live'`, id)
	if err != nil || tag.RowsAffected() == 0 {
		return err
	}
	rows, err := s.Pool.Query(ctx, `
		UPDATE room_members SET present=false, hand_raised=false WHERE room_id=$1 AND (present OR role='host') RETURNING user_id`, id)
	if err != nil {
		return err
	}
	var ids []string
	for rows.Next() {
		var u string
		if rows.Scan(&u) == nil {
			ids = append(ids, u)
		}
	}
	rows.Close()
	// Anyone still waiting to be let in is told too.
	if rows, err := s.Pool.Query(ctx, `DELETE FROM room_requests WHERE room_id=$1 RETURNING user_id`, id); err == nil {
		for rows.Next() {
			var u string
			if rows.Scan(&u) == nil {
				ids = append(ids, u)
			}
		}
		rows.Close()
	}
	for _, u := range ids {
		s.Notify.Send(u, map[string]any{"type": "room.ended", "room_id": id, "reason": reason})
	}
	if err := s.LK.Close(ctx, id); err != nil {
		slog.Warn("rooms: close in livekit", "room", id, "err", err)
	}
	return nil
}

// requireManager: I'm the host or a co-host of live room id, in it now.
// Returns my role.
func (s *Service) requireManager(ctx context.Context, me, id string) (string, error) {
	var status string
	err := s.Pool.QueryRow(ctx, `SELECT status FROM rooms WHERE id=$1`, id).Scan(&status)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrNotFound
	}
	if err != nil {
		return "", err
	}
	if status != "live" {
		return "", ErrEnded
	}
	var role string
	err = s.Pool.QueryRow(ctx, `SELECT role FROM room_members WHERE room_id=$1 AND user_id=$2 AND present`, id, me).Scan(&role)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && role != RoleHost && role != RoleCohost) {
		return "", ErrNotHost
	}
	return role, err
}

// speaks: the role may use mic and camera.
func speaks(role string) bool { return role != RoleListener }

// RaiseHand: someone in the room raises a hand (or lowers it): a listener
// asking to speak, or anyone, the host too, wanting attention.
func (s *Service) RaiseHand(ctx context.Context, me, id string, up bool) error {
	if err := s.on(); err != nil {
		return err
	}
	var was bool
	err := s.Pool.QueryRow(ctx, `
		UPDATE room_members m SET hand_raised=$3 FROM rooms r, room_members old
		WHERE m.room_id=$1 AND m.user_id=$2 AND m.present AND r.id=m.room_id AND r.status='live'
		  AND old.room_id=m.room_id AND old.user_id=m.user_id
		RETURNING old.hand_raised`, id, me, up).Scan(&was)
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrNotMember
	}
	if err != nil {
		return err
	}
	if up && !was {
		s.toManagers(ctx, id, me, map[string]any{"type": "room.hand", "room_id": id, "user": s.person(ctx, me)})
	}
	s.broadcast(ctx, id, "")
	return nil
}

// SetRole changes someone's role. Hosts and co-hosts make listeners
// speakers and move speakers back; only the host makes or unmakes co-hosts.
// Anyone can step down to listener themselves.
func (s *Service) SetRole(ctx context.Context, me, id, who, role string) error {
	if err := s.on(); err != nil {
		return err
	}
	if role != RoleCohost && role != RoleSpeaker && role != RoleListener {
		return ErrNotMember
	}
	mine := ""
	if !(me == who && role == RoleListener) {
		var err error
		if mine, err = s.requireManager(ctx, me, id); err != nil {
			return err
		}
		if role == RoleCohost && mine != RoleHost {
			return ErrNotHost
		}
	}
	err := pgx.BeginFunc(ctx, s.Pool, func(tx pgx.Tx) error {
		var cur string
		err := tx.QueryRow(ctx, `SELECT role FROM room_members WHERE room_id=$1 AND user_id=$2 AND present FOR UPDATE`, id, who).
			Scan(&cur)
		if errors.Is(err, pgx.ErrNoRows) || cur == RoleHost {
			return ErrNotMember
		}
		if err != nil {
			return err
		}
		// A co-host is moved only by the host (or steps down themselves).
		if cur == RoleCohost && me != who && mine != RoleHost {
			return ErrNotHost
		}
		if speaks(role) && !speaks(cur) {
			// Lock the room so two promotions can't both squeeze in.
			if _, err := tx.Exec(ctx, `SELECT 1 FROM rooms WHERE id=$1 FOR UPDATE`, id); err != nil {
				return err
			}
			var n int
			if err := tx.QueryRow(ctx, `SELECT count(*) FROM room_members WHERE room_id=$1 AND present AND role<>'listener'`, id).
				Scan(&n); err != nil {
				return err
			}
			if n >= s.Cfg.Get().MaxSpeakers {
				return ErrTooManySpeakers
			}
		}
		_, err = tx.Exec(ctx, `UPDATE room_members SET role=$3, hand_raised=false WHERE room_id=$1 AND user_id=$2`, id, who, role)
		return err
	})
	if err != nil {
		return err
	}
	if err := s.LK.SetSpeaker(ctx, id, who, speaks(role)); err != nil {
		slog.Warn("rooms: set speaker in livekit", "room", id, "err", err)
	}
	s.Notify.Send(who, map[string]any{"type": "room.role", "room_id": id, "role": role})
	s.broadcast(ctx, id, "")
	return nil
}

// Kick: a host or co-host removes someone; they can't come back to this
// room. Only the host removes a co-host; nobody removes the host.
func (s *Service) Kick(ctx context.Context, me, id, who string) error {
	if err := s.on(); err != nil {
		return err
	}
	mine, err := s.requireManager(ctx, me, id)
	if err != nil {
		return err
	}
	var target string
	err = s.Pool.QueryRow(ctx, `SELECT role FROM room_members WHERE room_id=$1 AND user_id=$2`, id, who).Scan(&target)
	if errors.Is(err, pgx.ErrNoRows) || target == RoleHost || me == who {
		return ErrNotMember
	}
	if err != nil {
		return err
	}
	if target == RoleCohost && mine != RoleHost {
		return ErrNotHost
	}
	tag, err := s.Pool.Exec(ctx, `
		UPDATE room_members SET banned=true, present=false, hand_raised=false, role='listener'
		WHERE room_id=$1 AND user_id=$2 AND role<>'host'`, id, who)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNotMember
	}
	_ = s.LK.Remove(ctx, id, who)
	s.Notify.Send(who, map[string]any{"type": "room.removed", "room_id": id, "reason": "kicked"})
	s.broadcast(ctx, id, "")
	return nil
}

// broadcast sends the room as it is now to everyone in it (but skip).
func (s *Service) broadcast(ctx context.Context, id, skip string) {
	r, err := s.Get(ctx, id)
	if err != nil {
		return
	}
	// Join requests go to hosts and co-hosts only.
	plain := *r
	plain.Requests = nil
	for _, m := range r.Members {
		if m.ID == skip {
			continue
		}
		if m.Role == RoleHost || m.Role == RoleCohost {
			s.Notify.Send(m.ID, map[string]any{"type": "room.updated", "room": r})
		} else {
			s.Notify.Send(m.ID, map[string]any{"type": "room.updated", "room": &plain})
		}
	}
}

// ---------------------------------------------------------------- upkeep

// Run keeps rooms in step with LiveKit until ctx ends: who is really in each
// room, per-minute fees as each minute starts, and ending rooms whose host
// has gone.
func (s *Service) Run(ctx context.Context) {
	if s.on() != nil {
		return
	}
	t := time.NewTicker(s.Cfg.Get().Tick)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
		if err := s.Sweep(ctx); err != nil {
			slog.Warn("rooms: sweep", "err", err)
		}
	}
}

// Sweep is one round of upkeep over all live rooms.
func (s *Service) Sweep(ctx context.Context) error {
	rows, err := s.Pool.Query(ctx, `SELECT id, host_id, fee_kind, fee FROM rooms WHERE status='live'`)
	if err != nil {
		return err
	}
	type live struct {
		id, host, kind string
		fee            int64
	}
	var rooms []live
	for rows.Next() {
		var r live
		if rows.Scan(&r.id, &r.host, &r.kind, &r.fee) == nil {
			rooms = append(rooms, r)
		}
	}
	rows.Close()
	for _, r := range rooms {
		if err := s.sweepRoom(ctx, r.id, r.host, r.kind, r.fee); err != nil {
			slog.Warn("rooms: sweep room", "room", r.id, "err", err)
		}
	}
	return nil
}

func (s *Service) sweepRoom(ctx context.Context, id, host, kind string, fee int64) error {
	in, err := s.LK.Participants(ctx, id)
	if err != nil {
		return err // LiveKit unreachable: change nothing rather than empty rooms
	}
	ids := make([]string, 0, len(in))
	for u := range in {
		ids = append(ids, u)
	}
	changed := false
	// LiveKit has them and so do we: seen now.
	allowed := map[string]bool{}
	rows, err := s.Pool.Query(ctx, `
		UPDATE room_members SET seen_at=now()
		WHERE room_id=$1 AND user_id = ANY($2::uuid[]) AND present AND NOT banned RETURNING user_id`, id, ids)
	if err != nil {
		return err
	}
	for rows.Next() {
		var u string
		if rows.Scan(&u) == nil {
			allowed[u] = true
		}
	}
	rows.Close()
	// LiveKit has someone we don't (left, removed, or an old token): out.
	// Coming back goes through Join, which takes any fee.
	for u := range in {
		if !allowed[u] {
			_ = s.LK.Remove(ctx, id, u)
		}
	}
	// Not in LiveKit, and past the time to connect: gone. A co-host gets
	// the hosts' grace, as the room may depend on them.
	tag, err := s.Pool.Exec(ctx, `
		UPDATE room_members SET present=false, hand_raised=false
		WHERE room_id=$1 AND present AND NOT (user_id = ANY($2::uuid[])) AND role <> 'host'
		  AND ((role <> 'cohost' AND joined_at < now() - make_interval(secs => $3))
		    OR (role = 'cohost' AND greatest(joined_at, coalesce(seen_at, joined_at)) < now() - make_interval(secs => $4)))`,
		id, ids, connectGrace.Seconds(), (s.Cfg.Get().HostGrace + connectGrace).Seconds())
	if err != nil {
		return err
	}
	changed = changed || tag.RowsAffected() > 0
	// No host or co-host left: gone longer than the grace ends the room.
	var cohosts bool
	if err := s.Pool.QueryRow(ctx, `
		SELECT EXISTS (SELECT 1 FROM room_members WHERE room_id=$1 AND present AND role='cohost')`, id).
		Scan(&cohosts); err != nil {
		return err
	}
	var last time.Time
	var hostPresent bool
	if err := s.Pool.QueryRow(ctx, `
		SELECT greatest(joined_at, coalesce(seen_at, joined_at)), present FROM room_members WHERE room_id=$1 AND user_id=$2`, id, host).
		Scan(&last, &hostPresent); err != nil {
		return err
	}
	if !cohosts && !in[host] && (!hostPresent || time.Since(last) > s.Cfg.Get().HostGrace+connectGrace) {
		return s.end(ctx, id, "host_left")
	}
	if kind == FeeMinute {
		n, err := s.chargeMinutes(ctx, id, host, fee)
		if err != nil {
			return err
		}
		changed = changed || n > 0
	}
	if changed {
		s.broadcast(ctx, id, "")
	}
	return nil
}

// chargeMinutes charges everyone present whose paid minute has run out for
// the next one; who can't pay is removed. Returns how many were removed.
func (s *Service) chargeMinutes(ctx context.Context, id, host string, fee int64) (int, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT user_id, minutes, paid_until FROM room_members
		WHERE room_id=$1 AND present AND role NOT IN ('host','cohost') AND (paid_until IS NULL OR paid_until <= now())`, id)
	if err != nil {
		return 0, err
	}
	type due struct {
		user    string
		minutes int
		until   *time.Time
	}
	var list []due
	for rows.Next() {
		var d due
		if rows.Scan(&d.user, &d.minutes, &d.until) == nil {
			list = append(list, d)
		}
	}
	rows.Close()
	removed := 0
	for _, d := range list {
		n := d.minutes + 1
		bal, err := s.Wallet.ChargeRoom(ctx, id, d.user, host, fee, fmt.Sprintf("room:%s:%s:min:%d", id, d.user, n))
		if errors.Is(err, wallet.ErrInsufficientFunds) {
			if _, err := s.Pool.Exec(ctx, `UPDATE room_members SET present=false, hand_raised=false WHERE room_id=$1 AND user_id=$2`,
				id, d.user); err != nil {
				return removed, err
			}
			_ = s.LK.Remove(ctx, id, d.user)
			s.Notify.Send(d.user, map[string]any{"type": "room.removed", "room_id": id, "reason": "no_money"})
			removed++
			continue
		}
		if err != nil {
			return removed, err
		}
		// The next minute follows on from the last one (no gap while they stay).
		from := time.Now()
		if d.until != nil && d.until.After(from.Add(-s.Cfg.Get().Tick*2)) {
			from = *d.until
		}
		until := from.Add(time.Minute)
		if _, err := s.Pool.Exec(ctx, `UPDATE room_members SET minutes=$3, paid_until=$4 WHERE room_id=$1 AND user_id=$2`,
			id, d.user, n, until); err != nil {
			return removed, err
		}
		s.Notify.Send(d.user, map[string]any{"type": "room.charged", "room_id": id, "balance": bal, "paid_until": until})
	}
	return removed, nil
}

// ------------------------------------------------------- join requests

// request: I ask to join approval room id. The hosts and co-hosts hear of
// it; I hear back with room.approved or room.request_rejected.
func (s *Service) request(ctx context.Context, me, id string) (*Joined, error) {
	if _, err := s.Pool.Exec(ctx, `
		INSERT INTO room_requests (room_id, user_id) VALUES ($1, $2)
		ON CONFLICT (room_id, user_id) DO NOTHING`, id, me); err != nil {
		return nil, err
	}
	s.toManagers(ctx, id, me, map[string]any{"type": "room.request", "room_id": id, "user": s.person(ctx, me)})
	s.broadcast(ctx, id, "")
	r, err := s.Get(ctx, id)
	if err != nil {
		return nil, err
	}
	r.Requests, r.Members = nil, nil
	return &Joined{Room: r, Role: RoleListener, Pending: true}, nil
}

// requests is who is asking to join room id, the oldest first.
func (s *Service) requests(ctx context.Context, id string) ([]Person, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT u.id, coalesce(u.display_name, ''), u.avatar_key
		FROM room_requests q JOIN users u ON u.id = q.user_id
		WHERE q.room_id = $1 ORDER BY q.requested_at`, id)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Person
	for rows.Next() {
		var p Person
		var key *string
		if err := rows.Scan(&p.ID, &p.Name, &key); err != nil {
			return nil, err
		}
		p.AvatarURL = s.avatar(key)
		out = append(out, p)
	}
	return out, rows.Err()
}

// Answer: a host or co-host lets someone asking in (approve) or not.
// Approved, they're told to join (and pay any fee then).
func (s *Service) Answer(ctx context.Context, me, id, who string, approve bool) error {
	if err := s.on(); err != nil {
		return err
	}
	if _, err := s.requireManager(ctx, me, id); err != nil {
		return err
	}
	tag, err := s.Pool.Exec(ctx, `DELETE FROM room_requests WHERE room_id=$1 AND user_id=$2`, id, who)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNoRequest
	}
	if approve {
		if _, err := s.Pool.Exec(ctx, `
			INSERT INTO room_members (room_id, user_id, role, present) VALUES ($1, $2, 'listener', false)
			ON CONFLICT (room_id, user_id) DO NOTHING`, id, who); err != nil {
			return err
		}
		s.Notify.Send(who, map[string]any{"type": "room.approved", "room_id": id})
	} else {
		s.Notify.Send(who, map[string]any{"type": "room.request_rejected", "room_id": id})
	}
	s.broadcast(ctx, id, "")
	return nil
}

// LowerHand: a host or co-host turns down someone's raised hand (or I
// lower my own).
func (s *Service) LowerHand(ctx context.Context, me, id, who string) error {
	if err := s.on(); err != nil {
		return err
	}
	if me != who {
		if _, err := s.requireManager(ctx, me, id); err != nil {
			return err
		}
	}
	tag, err := s.Pool.Exec(ctx, `
		UPDATE room_members SET hand_raised=false WHERE room_id=$1 AND user_id=$2 AND present AND hand_raised`, id, who)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNotMember
	}
	if me != who {
		s.Notify.Send(who, map[string]any{"type": "room.hand_rejected", "room_id": id})
	}
	s.broadcast(ctx, id, "")
	return nil
}

// person is user id as others see them.
func (s *Service) person(ctx context.Context, id string) Person {
	p := Person{ID: id}
	var key *string
	_ = s.Pool.QueryRow(ctx, `SELECT coalesce(display_name, ''), avatar_key FROM users WHERE id=$1`, id).Scan(&p.Name, &key)
	p.AvatarURL = s.avatar(key)
	return p
}

// toManagers sends msg to the hosts and co-hosts in room id now, but skip.
func (s *Service) toManagers(ctx context.Context, id, skip string, msg map[string]any) {
	rows, err := s.Pool.Query(ctx, `
		SELECT user_id FROM room_members
		WHERE room_id=$1 AND present AND role IN ('host','cohost') AND user_id<>$2`, id, skip)
	if err != nil {
		return
	}
	defer rows.Close()
	for rows.Next() {
		var u string
		if rows.Scan(&u) == nil {
			s.Notify.Send(u, msg)
		}
	}
}
