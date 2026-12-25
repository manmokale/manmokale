// Package social holds friendships and chat. People become friends during a
// call when both agree (one asks, the other accepts, or both ask); friends
// can then chat. A block ends the friendship.
package social

import (
	"context"
	"errors"
	"github.com/pavanyewale/manmokale/backend/internal/appcfg"
	"github.com/pavanyewale/manmokale/backend/internal/live"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pavanyewale/manmokale/backend/internal/user"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
)

var (
	ErrBlocked    = errors.New("blocked")
	ErrNotFriends = errors.New("not_friends")
	ErrBadMessage = errors.New("bad_message")
	ErrSelf       = errors.New("bad_request")
)

const MaxMessageRunes = 1000

// Notifier pushes realtime events (the WebSocket hub).
type Notifier interface {
	Send(userID string, msg any) bool
	IsOnline(userID string) bool
}

// Gifter charges a chat gift; inTx runs in its transaction.
type Gifter interface {
	// ChatGift: the catalog gift with this id (ErrUnknownGift, ErrDisabled).
	ChatGift(id string) (wallet.Gift, error)
	SendChatGift(ctx context.Context, fromID, toID, giftID string, inTx func(pgx.Tx, *wallet.SentGift) error) (*wallet.SentGift, error)
}

type Service struct {
	Pool   *pgxpool.Pool
	Users  *user.Repo
	Notify Notifier
	// Gifts in chat; nil turns them off.
	Gifts Gifter
	// Paid chat media; nil turns prices off.
	Paid PaidMedia
	// MediaSecret signs the expiring links to paid media.
	MediaSecret []byte
	// Limits: People page size and Recently joined limits (live settings).
	Limits *live.Value[appcfg.Users]
}

// Status of the relationship as seen by "me".
const (
	StatusNone     = "none"
	StatusOutgoing = "outgoing" // I asked, waiting for them
	StatusIncoming = "incoming" // they asked me
	StatusFriends  = "friends"
)

func pair(x, y string) (string, string) {
	if x < y {
		return x, y
	}
	return y, x
}

func (s *Service) blocked(ctx context.Context, x, y string) (bool, error) {
	var n int
	err := s.Pool.QueryRow(ctx, `
		SELECT count(*) FROM blocks
		WHERE (blocker_id=$1 AND blocked_id=$2) OR (blocker_id=$2 AND blocked_id=$1)`, x, y).Scan(&n)
	return n > 0, err
}

// Status returns how me and other are related.
func (s *Service) Status(ctx context.Context, me, other string) (string, error) {
	a, b := pair(me, other)
	var status, by string
	err := s.Pool.QueryRow(ctx, `SELECT status, requested_by FROM friendships WHERE user_a=$1 AND user_b=$2`, a, b).
		Scan(&status, &by)
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		return StatusNone, nil
	case err != nil:
		return "", err
	case status == "accepted":
		return StatusFriends, nil
	case by == me:
		return StatusOutgoing, nil
	default:
		return StatusIncoming, nil
	}
}

// Request asks other to be friends. If other already asked me, it accepts
// instead. Returns the new status and notifies the other person.
func (s *Service) Request(ctx context.Context, me, other string) (string, error) {
	if me == other {
		return "", ErrSelf
	}
	if b, err := s.blocked(ctx, me, other); err != nil {
		return "", err
	} else if b {
		return "", ErrBlocked
	}
	cur, err := s.Status(ctx, me, other)
	if err != nil {
		return "", err
	}
	switch cur {
	case StatusFriends, StatusOutgoing:
		return cur, nil
	case StatusIncoming:
		return StatusFriends, s.Accept(ctx, me, other)
	}
	a, b := pair(me, other)
	if _, err := s.Pool.Exec(ctx, `
		INSERT INTO friendships (user_a, user_b, status, requested_by) VALUES ($1, $2, 'pending', $3)
		ON CONFLICT DO NOTHING`, a, b, me); err != nil {
		return "", err
	}
	if p, err := s.Users.Public(ctx, me); err == nil {
		s.Notify.Send(other, map[string]any{"type": "friend.request", "from": p})
	}
	return StatusOutgoing, nil
}

// RequestFromProfile asks other to be friends from their profile page. Only
// public profiles take requests this way; if they already asked me it
// accepts, whatever their profile.
func (s *Service) RequestFromProfile(ctx context.Context, me, other string) (string, error) {
	cur, err := s.Status(ctx, me, other)
	if err != nil {
		return "", err
	}
	if cur == StatusNone {
		pub, err := s.IsPublic(ctx, other)
		if err != nil {
			return "", err
		}
		if !pub {
			return "", ErrPrivate
		}
	}
	return s.Request(ctx, me, other)
}

// Accept turns their pending request into a friendship.
func (s *Service) Accept(ctx context.Context, me, other string) error {
	a, b := pair(me, other)
	tag, err := s.Pool.Exec(ctx, `
		UPDATE friendships SET status='accepted', accepted_at=now()
		WHERE user_a=$1 AND user_b=$2 AND status='pending' AND requested_by=$3`, a, b, other)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return nil // nothing pending (already friends, or withdrawn)
	}
	for _, x := range [][2]string{{me, other}, {other, me}} {
		if p, err := s.Users.Public(ctx, x[1]); err == nil {
			s.Notify.Send(x[0], map[string]any{"type": "friend.accepted", "friend": p})
		}
	}
	return nil
}

// Remove declines a request, withdraws mine, or unfriends.
func (s *Service) Remove(ctx context.Context, me, other string) error {
	a, b := pair(me, other)
	tag, err := s.Pool.Exec(ctx, `DELETE FROM friendships WHERE user_a=$1 AND user_b=$2`, a, b)
	if err == nil && tag.RowsAffected() > 0 {
		s.Notify.Send(other, map[string]any{"type": "friend.removed", "user_id": me})
	}
	return err
}

type Message struct {
	ID        int64      `json:"id"`
	From      string     `json:"from"`
	To        string     `json:"to"`
	Body      string     `json:"body"`
	CreatedAt time.Time  `json:"created_at"`
	ReadAt    *time.Time `json:"read_at,omitempty"`
	Gift      *MsgGift   `json:"gift,omitempty"`
	Media     *MsgMedia  `json:"media,omitempty"`
	// GiftRequest: the sender asks the other for this gift.
	GiftRequest *MsgGiftRequest `json:"gift_request,omitempty"`
}

// MsgGift: the message is a gift (its body is the emoji).
type MsgGift struct {
	GiftID string `json:"gift_id"`
	Emoji  string `json:"emoji"`
	Price  int64  `json:"price"`
	Net    int64  `json:"net"` // what the receiver got
}

type Friend struct {
	user.PublicProfile
	Online      bool      `json:"online"`
	CallsOpen   bool      `json:"calls_open"` // they take calls from friends
	Since       time.Time `json:"since"`
	LastMessage *Message  `json:"last_message,omitempty"`
	Unread      int       `json:"unread"`
}

type Request struct {
	User user.PublicProfile `json:"user"`
	At   time.Time          `json:"at"`
}

type List struct {
	// Whether friends can call me directly.
	CallsOpen bool      `json:"calls_open"`
	Friends   []Friend  `json:"friends"`
	Incoming  []Request `json:"incoming"`
	Outgoing  []Request `json:"outgoing"`
}

// List returns friends (most recent chat first) and pending requests.
func (s *Service) List(ctx context.Context, me string) (*List, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT CASE WHEN f.user_a=$1 THEN f.user_b ELSE f.user_a END AS other,
		       f.status, f.requested_by, COALESCE(f.accepted_at, f.created_at)
		FROM friendships f
		WHERE (f.user_a=$1 OR f.user_b=$1)
		  AND NOT EXISTS (SELECT 1 FROM blocks bl WHERE
		        (bl.blocker_id=$1 AND bl.blocked_id IN (f.user_a, f.user_b)) OR
		        (bl.blocked_id=$1 AND bl.blocker_id IN (f.user_a, f.user_b)))`, me)
	if err != nil {
		return nil, err
	}
	type row struct {
		other, status, by string
		at                time.Time
	}
	var rs []row
	for rows.Next() {
		var r row
		if err := rows.Scan(&r.other, &r.status, &r.by, &r.at); err != nil {
			rows.Close()
			return nil, err
		}
		rs = append(rs, r)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, err
	}
	out := &List{Friends: []Friend{}, Incoming: []Request{}, Outgoing: []Request{}}
	for _, r := range rs {
		p, err := s.Users.Public(ctx, r.other)
		if err != nil {
			continue
		}
		switch {
		case r.status == "accepted":
			f := Friend{PublicProfile: *p, Online: s.Notify.IsOnline(r.other), Since: r.at}
			f.CallsOpen, _ = s.CallsOpen(ctx, r.other)
			a, b := pair(me, r.other)
			var m Message
			var unlocked bool
			err := s.Pool.QueryRow(ctx, `
				SELECT id, sender, body, created_at, read_at, gift, media, gift_request,
				       EXISTS (SELECT 1 FROM media_unlocks u WHERE u.message_id = messages.id) FROM messages
				WHERE user_a=$1 AND user_b=$2 ORDER BY id DESC LIMIT 1`, a, b).
				Scan(&m.ID, &m.From, &m.Body, &m.CreatedAt, &m.ReadAt, &m.Gift, &m.Media, &m.GiftRequest, &unlocked)
			if err == nil {
				s.viewMedia(&m, me, unlocked)
				m.To = r.other
				if m.From == r.other {
					m.To = me
				}
				f.LastMessage = &m
			}
			_ = s.Pool.QueryRow(ctx, `
				SELECT count(*) FROM messages
				WHERE user_a=$1 AND user_b=$2 AND sender=$3 AND read_at IS NULL`, a, b, r.other).Scan(&f.Unread)
			out.Friends = append(out.Friends, f)
		case r.by == me:
			out.Outgoing = append(out.Outgoing, Request{User: *p, At: r.at})
		default:
			out.Incoming = append(out.Incoming, Request{User: *p, At: r.at})
		}
	}
	sortFriends(out.Friends)
	if out.CallsOpen, err = s.CallsOpen(ctx, me); err != nil {
		return nil, err
	}
	return out, nil
}

func lastActivity(f Friend) time.Time {
	if f.LastMessage != nil {
		return f.LastMessage.CreatedAt
	}
	return f.Since
}

func sortFriends(fs []Friend) {
	for i := 1; i < len(fs); i++ {
		for j := i; j > 0 && lastActivity(fs[j]).After(lastActivity(fs[j-1])); j-- {
			fs[j], fs[j-1] = fs[j-1], fs[j]
		}
	}
}

func (s *Service) requireFriends(ctx context.Context, me, other string) error {
	st, err := s.Status(ctx, me, other)
	if err != nil {
		return err
	}
	if st != StatusFriends {
		return ErrNotFriends
	}
	if b, err := s.blocked(ctx, me, other); err != nil {
		return err
	} else if b {
		return ErrBlocked
	}
	return nil
}

// Send stores a chat message and delivers it to the friend if online.
func (s *Service) Send(ctx context.Context, me, other, body string) (*Message, error) {
	body = strings.TrimSpace(body)
	if body == "" || utf8.RuneCountInString(body) > MaxMessageRunes {
		return nil, ErrBadMessage
	}
	if err := s.requireFriends(ctx, me, other); err != nil {
		return nil, err
	}
	a, b := pair(me, other)
	m := &Message{From: me, To: other, Body: body}
	if err := s.Pool.QueryRow(ctx, `
		INSERT INTO messages (user_a, user_b, sender, body) VALUES ($1, $2, $3, $4)
		RETURNING id, created_at`, a, b, me, body).Scan(&m.ID, &m.CreatedAt); err != nil {
		return nil, err
	}
	s.Notify.Send(other, map[string]any{"type": "chat.message", "message": m})
	return m, nil
}

// SendGift sends a friend a gift in chat: paid now, credited to them now,
// and shown in the chat as a message. Returns the message and my balance.
func (s *Service) SendGift(ctx context.Context, me, other, giftID string) (*Message, int64, error) {
	if s.Gifts == nil {
		return nil, 0, wallet.ErrDisabled
	}
	if err := s.requireFriends(ctx, me, other); err != nil {
		return nil, 0, err
	}
	a, b := pair(me, other)
	m := &Message{From: me, To: other}
	g, err := s.Gifts.SendChatGift(ctx, me, other, giftID, func(tx pgx.Tx, g *wallet.SentGift) error {
		m.Body = g.Emoji
		m.Gift = &MsgGift{GiftID: g.GiftID, Emoji: g.Emoji, Price: g.Price, Net: g.Net}
		return tx.QueryRow(ctx, `
			INSERT INTO messages (user_a, user_b, sender, body, gift) VALUES ($1, $2, $3, $4, $5)
			RETURNING id, created_at`, a, b, me, m.Body, m.Gift).Scan(&m.ID, &m.CreatedAt)
	})
	if err != nil {
		return nil, 0, err
	}
	s.Notify.Send(other, map[string]any{"type": "chat.message", "message": m})
	return m, g.Balance, nil
}

// Messages returns up to limit messages before the given id (0 = latest), newest first.
func (s *Service) Messages(ctx context.Context, me, other string, before int64, limit int) ([]Message, error) {
	if err := s.requireFriends(ctx, me, other); err != nil {
		return nil, err
	}
	a, b := pair(me, other)
	if before <= 0 {
		before = 1<<62 - 1
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT id, sender, body, created_at, read_at, gift, media, gift_request,
				       EXISTS (SELECT 1 FROM media_unlocks u WHERE u.message_id = messages.id) FROM messages
		WHERE user_a=$1 AND user_b=$2 AND id < $3 ORDER BY id DESC LIMIT $4`, a, b, before, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Message{}
	for rows.Next() {
		var m Message
		var unlocked bool
		if err := rows.Scan(&m.ID, &m.From, &m.Body, &m.CreatedAt, &m.ReadAt, &m.Gift, &m.Media, &m.GiftRequest, &unlocked); err != nil {
			return nil, err
		}
		s.viewMedia(&m, me, unlocked)
		m.To = other
		if m.From == other {
			m.To = me
		}
		out = append(out, m)
	}
	return out, rows.Err()
}

// MarkRead marks their messages to me as read and tells them (read ticks).
func (s *Service) MarkRead(ctx context.Context, me, other string) error {
	a, b := pair(me, other)
	var upto *int64
	err := s.Pool.QueryRow(ctx, `
		WITH u AS (
			UPDATE messages SET read_at=now()
			WHERE user_a=$1 AND user_b=$2 AND sender=$3 AND read_at IS NULL
			RETURNING id)
		SELECT max(id) FROM u`, a, b, other).Scan(&upto)
	if err != nil {
		return err
	}
	if upto != nil {
		s.Notify.Send(other, map[string]any{"type": "chat.read", "user_id": me, "upto": *upto})
	}
	return nil
}
