package social

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/wallet"
)

// Asking a friend for a gift in chat. The request is a message; the friend
// can send it (they pay, the asker is credited like any chat gift) or
// decline, and the asker can cancel while it is pending.

var (
	// ErrRequestClosed: the request was already sent, declined or cancelled.
	ErrRequestClosed = errors.New("request_closed")
	// ErrRequestNotFound: no such request in this chat, or not mine to answer.
	ErrRequestNotFound = errors.New("request_not_found")
	// ErrTooManyRequests: too many of my requests are still waiting.
	ErrTooManyRequests = errors.New("too_many_requests")
)

// MaxPendingGiftRequests: open requests one person may have in a chat.
const MaxPendingGiftRequests = 3

// Gift request states.
const (
	RequestPending   = "pending"
	RequestSent      = "sent"
	RequestDeclined  = "declined"
	RequestCancelled = "cancelled"
)

// MsgGiftRequest: the message asks the other person for this gift.
type MsgGiftRequest struct {
	GiftID string `json:"gift_id"`
	Emoji  string `json:"emoji"`
	Price  int64  `json:"price"` // when asked; sending charges the current price
	Status string `json:"status"`
	// Set once sent: what was paid and what the asker got.
	Paid     int64      `json:"paid,omitempty"`
	Net      int64      `json:"net,omitempty"`
	AnswerAt *time.Time `json:"answered_at,omitempty"`
}

// RequestGift asks a friend, in our chat, to send me a gift.
func (s *Service) RequestGift(ctx context.Context, me, other, giftID string) (*Message, error) {
	if s.Gifts == nil {
		return nil, wallet.ErrDisabled
	}
	g, err := s.Gifts.ChatGift(giftID)
	if err != nil {
		return nil, err
	}
	if err := s.requireFriends(ctx, me, other); err != nil {
		return nil, err
	}
	a, b := pair(me, other)
	m := &Message{From: me, To: other, Body: g.Emoji, GiftRequest: &MsgGiftRequest{
		GiftID: g.ID, Emoji: g.Emoji, Price: g.Price, Status: RequestPending,
	}}
	// One statement: the count and the insert can't race into a 4th request.
	err = s.Pool.QueryRow(ctx, `
		INSERT INTO messages (user_a, user_b, sender, body, gift_request)
		SELECT $1, $2, $3, $4, $5
		WHERE (SELECT count(*) FROM messages
		       WHERE user_a=$1 AND user_b=$2 AND sender=$3
		         AND gift_request->>'status' = 'pending') < $6
		RETURNING id, created_at`,
		a, b, me, m.Body, m.GiftRequest, MaxPendingGiftRequests).Scan(&m.ID, &m.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrTooManyRequests
	}
	if err != nil {
		return nil, err
	}
	s.Notify.Send(other, map[string]any{"type": "chat.message", "message": m})
	return m, nil
}

// SendRequestedGift pays for the gift a friend asked me for: charged to me,
// credited to them, and the request marked sent, all in one transaction.
// Returns the updated request message and my balance.
func (s *Service) SendRequestedGift(ctx context.Context, me, other string, msgID int64) (*Message, int64, error) {
	if s.Gifts == nil {
		return nil, 0, wallet.ErrDisabled
	}
	if err := s.requireFriends(ctx, me, other); err != nil {
		return nil, 0, err
	}
	m, err := s.giftRequest(ctx, s.Pool, me, other, msgID)
	if err != nil {
		return nil, 0, err
	}
	if m.From != other {
		return nil, 0, ErrRequestNotFound // only the asked one can send it
	}
	if m.GiftRequest.Status != RequestPending {
		return nil, 0, ErrRequestClosed
	}
	g, err := s.Gifts.SendChatGift(ctx, me, other, m.GiftRequest.GiftID, func(tx pgx.Tx, g *wallet.SentGift) error {
		// Locked and checked again inside the payment: paid at most once.
		locked, err := s.giftRequest(ctx, tx, me, other, msgID, "FOR UPDATE")
		if err != nil {
			return err
		}
		if locked.GiftRequest.Status != RequestPending {
			return ErrRequestClosed
		}
		now := time.Now()
		locked.GiftRequest.Status = RequestSent
		locked.GiftRequest.Paid, locked.GiftRequest.Net = g.Price, g.Net
		locked.GiftRequest.AnswerAt = &now
		m = locked
		_, err = tx.Exec(ctx, `UPDATE messages SET gift_request=$2 WHERE id=$1`, msgID, locked.GiftRequest)
		return err
	})
	if err != nil {
		return nil, 0, err
	}
	s.giftRequestChanged(me, other, m)
	return m, g.Balance, nil
}

// DeclineGiftRequest: I won't send the gift a friend asked me for.
func (s *Service) DeclineGiftRequest(ctx context.Context, me, other string, msgID int64) (*Message, error) {
	return s.closeGiftRequest(ctx, me, other, msgID, other, RequestDeclined)
}

// CancelGiftRequest: I take back my own request while it is pending.
func (s *Service) CancelGiftRequest(ctx context.Context, me, other string, msgID int64) (*Message, error) {
	return s.closeGiftRequest(ctx, me, other, msgID, me, RequestCancelled)
}

// closeGiftRequest moves a pending request asked by asker to status.
func (s *Service) closeGiftRequest(ctx context.Context, me, other string, msgID int64, asker, status string) (*Message, error) {
	if err := s.requireFriends(ctx, me, other); err != nil {
		return nil, err
	}
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	m, err := s.giftRequest(ctx, tx, me, other, msgID, "FOR UPDATE")
	if err != nil {
		return nil, err
	}
	if m.From != asker {
		return nil, ErrRequestNotFound
	}
	if m.GiftRequest.Status != RequestPending {
		return nil, ErrRequestClosed
	}
	now := time.Now()
	m.GiftRequest.Status, m.GiftRequest.AnswerAt = status, &now
	if _, err := tx.Exec(ctx, `UPDATE messages SET gift_request=$2 WHERE id=$1`, msgID, m.GiftRequest); err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	s.giftRequestChanged(me, other, m)
	return m, nil
}

// giftRequest loads a gift request message of our chat.
func (s *Service) giftRequest(ctx context.Context, q interface {
	QueryRow(context.Context, string, ...any) pgx.Row
}, me, other string, msgID int64, lock ...string) (*Message, error) {
	a, b := pair(me, other)
	sql := `SELECT id, sender, body, created_at, read_at, gift_request FROM messages
		WHERE id=$1 AND user_a=$2 AND user_b=$3 AND gift_request IS NOT NULL`
	if len(lock) > 0 {
		sql += " " + lock[0]
	}
	m := &Message{}
	err := q.QueryRow(ctx, sql, msgID, a, b).Scan(&m.ID, &m.From, &m.Body, &m.CreatedAt, &m.ReadAt, &m.GiftRequest)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrRequestNotFound
	}
	if err != nil {
		return nil, err
	}
	m.To = other
	if m.From == other {
		m.To = me
	}
	return m, nil
}

// giftRequestChanged tells the other person (my own screen has the reply).
func (s *Service) giftRequestChanged(me, other string, m *Message) {
	s.Notify.Send(other, map[string]any{"type": "chat.updated", "message": m})
}
