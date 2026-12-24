package rooms

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/reactions"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
)

var (
	ErrBadEmoji   = errors.New("bad_emoji")
	ErrGiftTarget = errors.New("gift_target")
	ErrBadText    = errors.New("bad_text")
)

// MaxChatRunes caps one live chat message.
const MaxChatRunes = 300

// chatEvery: one chat message per person this often.
const chatEvery = 700 * time.Millisecond

// reactEvery: one emoji per person this often; faster taps are dropped
// (everyone in the room gets each one).
const reactEvery = 150 * time.Millisecond

var (
	reactMu   sync.Mutex
	lastReact = map[string]time.Time{}
)

// throttle: whether key may act now (at most once per every); old keys are
// forgotten now and then so the map stays small.
func throttle(key string, every time.Duration) bool {
	reactMu.Lock()
	defer reactMu.Unlock()
	now := time.Now()
	if now.Sub(lastReact[key]) < every {
		return false
	}
	lastReact[key] = now
	if len(lastReact) > 10000 {
		for k, t := range lastReact {
			if now.Sub(t) > time.Minute {
				delete(lastReact, k)
			}
		}
	}
	return true
}

// Chat sends a live chat message to everyone in the room now. It isn't
// stored: whoever is in the room gets it, nobody else ever will.
func (s *Service) Chat(ctx context.Context, me, id, text string) error {
	if err := s.on(); err != nil {
		return err
	}
	// One line, no control characters, trimmed.
	text = strings.Map(func(r rune) rune {
		if r == '\n' || r == '\t' {
			return ' '
		}
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, text)
	text = strings.Join(strings.Fields(text), " ")
	if text == "" || utf8.RuneCountInString(text) > MaxChatRunes {
		return ErrBadText
	}
	if _, err := s.presentRole(ctx, id, me); err != nil {
		return err
	}
	if !throttle("chat:"+id+":"+me, chatEvery) {
		return nil
	}
	var name string
	var key *string
	_ = s.Pool.QueryRow(ctx, `SELECT coalesce(display_name, ''), avatar_key FROM users WHERE id=$1`, me).Scan(&name, &key)
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	s.toRoom(ctx, id, me, map[string]any{
		"type": "room.chat", "room_id": id, "id": hex.EncodeToString(b),
		"from": map[string]any{"id": me, "name": name, "avatar_url": s.avatar(key)},
		"text": text, "at": time.Now().UTC(),
	})
	return nil
}

// React sends an emoji to everyone in the room. Only the emojis calls allow
// are sent, so this can't carry free text.
func (s *Service) React(ctx context.Context, me, id, emoji string) error {
	if err := s.on(); err != nil {
		return err
	}
	if !reactions.Allowed[emoji] {
		return ErrBadEmoji
	}
	if _, err := s.presentRole(ctx, id, me); err != nil {
		return err
	}
	if !throttle(id+":"+me, reactEvery) {
		return nil
	}
	s.toRoom(ctx, id, me, map[string]any{"type": "room.reaction", "room_id": id, "from": me, "emoji": emoji})
	return nil
}

// Gift sends a gift to someone speaking in the room (the host, a co-host or
// a speaker): I pay now and they get it, minus the cut, at once. Everyone
// in the room sees it.
func (s *Service) Gift(ctx context.Context, me, id, to, giftID string) (*wallet.SentGift, error) {
	if err := s.on(); err != nil {
		return nil, err
	}
	if me == to {
		return nil, ErrGiftTarget
	}
	if _, err := s.presentRole(ctx, id, me); err != nil {
		return nil, err
	}
	role, err := s.presentRole(ctx, id, to)
	if err != nil {
		return nil, err
	}
	if !speaks(role) {
		return nil, ErrGiftTarget
	}
	g, err := s.Wallet.SendChatGift(ctx, me, to, giftID, func(tx pgx.Tx, g *wallet.SentGift) error {
		_, err := tx.Exec(ctx, `UPDATE gifts SET room_id=$1 WHERE id=$2`, id, g.ID)
		return err
	})
	if err != nil {
		return nil, err
	}
	var fromName, toName string
	_ = s.Pool.QueryRow(ctx, `SELECT coalesce(display_name, '') FROM users WHERE id=$1`, me).Scan(&fromName)
	_ = s.Pool.QueryRow(ctx, `SELECT coalesce(display_name, '') FROM users WHERE id=$1`, to).Scan(&toName)
	s.toRoom(ctx, id, me, map[string]any{
		"type": "room.gift", "room_id": id,
		"from": map[string]any{"id": me, "name": fromName},
		"to":   map[string]any{"id": to, "name": toName},
		"gift": map[string]any{"gift_id": g.GiftID, "emoji": g.Emoji, "price": g.Price, "net": g.Net},
	})
	s.broadcast(ctx, id, "") // the room's gift total and top gifters
	return g, nil
}

// Gifter is someone who has sent gifts in a room: how much in all.
type Gifter struct {
	Person
	Total int64 `json:"total"` // coins' worth, in paise
	Count int   `json:"count"`
}

// Gifters is everyone who has sent gifts in room id, the most generous
// first.
func (s *Service) Gifters(ctx context.Context, id string) ([]Gifter, error) {
	if err := s.on(); err != nil {
		return nil, err
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT u.id, coalesce(u.display_name, ''), u.avatar_key, sum(g.price), count(*)
		FROM gifts g JOIN users u ON u.id = g.from_user
		WHERE g.room_id = $1
		GROUP BY u.id
		ORDER BY 4 DESC, max(g.created_at)
		LIMIT 200`, id)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Gifter{}
	for rows.Next() {
		var g Gifter
		var key *string
		if err := rows.Scan(&g.ID, &g.Name, &key, &g.Total, &g.Count); err != nil {
			return nil, err
		}
		g.AvatarURL = s.avatar(key)
		out = append(out, g)
	}
	return out, rows.Err()
}

// presentRole is who's role in live room id, if they're in it now.
func (s *Service) presentRole(ctx context.Context, id, who string) (string, error) {
	var role, status string
	err := s.Pool.QueryRow(ctx, `
		SELECT m.role, r.status FROM room_members m JOIN rooms r ON r.id = m.room_id
		WHERE m.room_id=$1 AND m.user_id=$2 AND m.present`, id, who).Scan(&role, &status)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrNotMember
	}
	if err != nil {
		return "", err
	}
	if status != "live" {
		return "", ErrEnded
	}
	return role, nil
}

// toRoom sends msg to everyone in room id now but skip.
func (s *Service) toRoom(ctx context.Context, id, skip string, msg map[string]any) {
	rows, err := s.Pool.Query(ctx, `SELECT user_id FROM room_members WHERE room_id=$1 AND present AND user_id<>$2`, id, skip)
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
