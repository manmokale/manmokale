package rooms

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/reactions"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
)

var (
	ErrBadEmoji   = errors.New("bad_emoji")
	ErrGiftTarget = errors.New("gift_target")
)

// reactEvery: one emoji per person this often; faster taps are dropped
// (everyone in the room gets each one).
const reactEvery = 150 * time.Millisecond

var (
	reactMu   sync.Mutex
	lastReact = map[string]time.Time{}
)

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
	reactMu.Lock()
	now := time.Now()
	key := id + ":" + me
	tooSoon := now.Sub(lastReact[key]) < reactEvery
	if !tooSoon {
		lastReact[key] = now
	}
	// Keep the map small: forget old entries now and then.
	if len(lastReact) > 10000 {
		for k, t := range lastReact {
			if now.Sub(t) > time.Minute {
				delete(lastReact, k)
			}
		}
	}
	reactMu.Unlock()
	if tooSoon {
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
	g, err := s.Wallet.SendChatGift(ctx, me, to, giftID, nil)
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
	return g, nil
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
