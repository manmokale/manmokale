package wallet

import (
	"context"
	"errors"
	"strconv"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
)

// ErrAlreadyUnlocked: the buyer has already paid for this media.
var ErrAlreadyUnlocked = errors.New("already_unlocked")

// Unlock is one paid opening of chat media.
type Unlock struct {
	Price   int64 `json:"price"`
	Net     int64 `json:"net"` // what the sender got
	Balance int64 `json:"-"`   // buyer's balance after paying
}

// UnlockMedia charges buyer price to open message messageID from seller, and
// credits the seller at once, minus the cut. A second call for the same
// message and buyer charges nothing and returns ErrAlreadyUnlocked.
func (s *Service) UnlockMedia(ctx context.Context, buyer, seller string, messageID, price int64) (*Unlock, error) {
	if !s.Cfg().Enabled || !s.Cfg().Media.Enabled {
		return nil, ErrDisabled
	}
	if price <= 0 {
		return nil, ErrBadAmount
	}
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	bal, err := billing.BalanceTx(ctx, tx, buyer)
	if err != nil {
		return nil, err
	}
	cutBps := s.Cfg().Media.PlatformCutBps
	net, cut := Split(price, cutBps)
	// The row is the receipt: its key stops a double tap from paying twice.
	tag, err := tx.Exec(ctx, `
		INSERT INTO media_unlocks (message_id, user_id, price, cut_bps, net) VALUES ($1, $2, $3, $4, $5)
		ON CONFLICT DO NOTHING`, messageID, buyer, price, cutBps, net)
	if err != nil {
		return nil, err
	}
	if tag.RowsAffected() == 0 {
		return nil, ErrAlreadyUnlocked
	}
	if bal < price {
		return nil, ErrInsufficientFunds
	}
	id := strconv.FormatInt(messageID, 10)
	if err := billing.Post(ctx, tx, buyer, nil, "media_purchase", -price, "media:"+id+":"+buyer+":buy",
		map[string]any{"message_id": messageID, "to": seller}); err != nil {
		return nil, err
	}
	if net > 0 {
		if err := billing.Post(ctx, tx, seller, nil, "media_earning", net, "media:"+id+":"+buyer+":earn",
			map[string]any{"message_id": messageID, "from": buyer, "gross": price, "cut": cut}); err != nil {
			return nil, err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	return &Unlock{Price: price, Net: net, Balance: bal - price}, nil
}

// MediaPriceAllowed reports whether price is one people can put on chat media.
func (s *Service) MediaPriceAllowed(price int64) bool { return s.Cfg().MediaPriceAllowed(price) }

// UnlockStory charges buyer price to open seller's paid story, and credits
// the seller at once, minus the cut (the same prices and cut as chat media).
// A second call for the same story and buyer charges nothing and returns
// ErrAlreadyUnlocked.
func (s *Service) UnlockStory(ctx context.Context, buyer, seller, storyID string, price int64) (*Unlock, error) {
	if !s.Cfg().Enabled || !s.Cfg().Media.Enabled {
		return nil, ErrDisabled
	}
	if price <= 0 {
		return nil, ErrBadAmount
	}
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	bal, err := billing.BalanceTx(ctx, tx, buyer)
	if err != nil {
		return nil, err
	}
	cutBps := s.Cfg().Media.PlatformCutBps
	net, cut := Split(price, cutBps)
	tag, err := tx.Exec(ctx, `
		INSERT INTO story_unlocks (story_id, user_id, price, cut_bps, net) VALUES ($1, $2, $3, $4, $5)
		ON CONFLICT DO NOTHING`, storyID, buyer, price, cutBps, net)
	if err != nil {
		return nil, err
	}
	if tag.RowsAffected() == 0 {
		return nil, ErrAlreadyUnlocked
	}
	if bal < price {
		return nil, ErrInsufficientFunds
	}
	if err := billing.Post(ctx, tx, buyer, nil, "story_purchase", -price, "story:"+storyID+":"+buyer+":buy",
		map[string]any{"story_id": storyID, "to": seller}); err != nil {
		return nil, err
	}
	if net > 0 {
		if err := billing.Post(ctx, tx, seller, nil, "story_earning", net, "story:"+storyID+":"+buyer+":earn",
			map[string]any{"story_id": storyID, "from": buyer, "gross": price, "cut": cut}); err != nil {
			return nil, err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	return &Unlock{Price: price, Net: net, Balance: bal - price}, nil
}
