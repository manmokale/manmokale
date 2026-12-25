package wallet

import (
	"context"
	"errors"
	"fmt"
	"github.com/pavanyewale/manmokale/backend/internal/live"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
)

var (
	ErrDisabled          = errors.New("wallet_disabled")
	ErrBadAmount         = errors.New("bad_amount")
	ErrOrderNotFound     = errors.New("order_not_found")
	ErrBadSignature      = errors.New("bad_signature")
	ErrUnknownGift       = errors.New("unknown_gift")
	ErrInsufficientFunds = errors.New("insufficient_balance")
)

type Service struct {
	// cfg is the live wallet settings (admins change them).
	cfg     *live.Value[Config]
	Pool    *pgxpool.Pool
	Gateway Gateway
}

// New returns the service with the configured gateway.
func New(cfg *live.Value[Config], pool *pgxpool.Pool) *Service {
	s := &Service{cfg: cfg, Pool: pool}
	// The gateway is fixed at start: its settings and secret are not admin-edited.
	if p := cfg.Get().Payments; p.Provider == "dummy" {
		s.Gateway = Dummy{Secret: []byte(p.DummySecret)}
	}
	return s
}

// Cfg is the current wallet settings; do not modify it.
func (s *Service) Cfg() *Config { return s.cfg.Get() }

// Dummy returns the dummy gateway when it is the configured provider.
func (s *Service) Dummy() (Dummy, bool) {
	d, ok := s.Gateway.(Dummy)
	return d, ok && s.Cfg().Enabled
}

// ---------------------------------------------------------------- top-ups

type Order struct {
	ID       string         `json:"order_id"`
	Amount   int64          `json:"amount"`
	Currency string         `json:"currency"`
	Provider string         `json:"provider"`
	Status   string         `json:"status"`
	Checkout map[string]any `json:"checkout,omitempty"`
	ref      string
	userID   string
}

func (s *Service) CreateOrder(ctx context.Context, userID string, amount int64) (*Order, error) {
	if !s.Cfg().Enabled || s.Gateway == nil {
		return nil, ErrDisabled
	}
	if amount < s.Cfg().MinTopup || amount > s.Cfg().MaxTopup {
		return nil, ErrBadAmount
	}
	ref, checkout, err := s.Gateway.CreateOrder(amount, s.Cfg().Currency)
	if err != nil {
		return nil, fmt.Errorf("gateway create order: %w", err)
	}
	o := &Order{ID: newUUID(), Amount: amount, Currency: s.Cfg().Currency, Provider: s.Gateway.Name(),
		Status: "created", Checkout: checkout}
	_, err = s.Pool.Exec(ctx, `
		INSERT INTO payment_orders (id, user_id, amount, currency, provider, provider_ref)
		VALUES ($1, $2, $3, $4, $5, $6)`, o.ID, userID, amount, o.Currency, o.Provider, ref)
	return o, err
}

func (s *Service) order(ctx context.Context, orderID string) (*Order, error) {
	o := &Order{ID: orderID}
	err := s.Pool.QueryRow(ctx, `
		SELECT user_id, amount, currency, provider, provider_ref, status FROM payment_orders WHERE id=$1`, orderID).
		Scan(&o.userID, &o.Amount, &o.Currency, &o.Provider, &o.ref, &o.Status)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrOrderNotFound
	}
	return o, err
}

// OrderRef returns the gateway order id of a user's order (for the dummy checkout).
func (s *Service) OrderRef(ctx context.Context, userID, orderID string) (string, error) {
	o, err := s.order(ctx, orderID)
	if err != nil {
		return "", err
	}
	if o.userID != userID {
		return "", ErrOrderNotFound
	}
	return o.ref, nil
}

// Complete verifies a payment for an order and credits the wallet once.
// Called by the app after checkout and by the provider's webhook; whichever
// arrives second is a no-op. Returns the order (status paid) and the balance.
func (s *Service) Complete(ctx context.Context, userID, orderID, paymentID, signature string) (*Order, int64, error) {
	o, err := s.order(ctx, orderID)
	if err != nil {
		return nil, 0, err
	}
	if userID != "" && o.userID != userID {
		return nil, 0, ErrOrderNotFound
	}
	if s.Gateway == nil || !s.Gateway.Verify(o.ref, paymentID, signature) {
		return nil, 0, ErrBadSignature
	}
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return nil, 0, err
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `
		UPDATE payment_orders SET status='paid', payment_id=$2, paid_at=now()
		WHERE id=$1 AND status <> 'paid'`, orderID, paymentID); err != nil {
		return nil, 0, err
	}
	if err := billing.Post(ctx, tx, o.userID, nil, "topup", o.Amount, "topup:"+orderID,
		map[string]any{"order_id": orderID, "provider": o.Provider, "payment_id": paymentID}); err != nil {
		return nil, 0, err
	}
	bal, err := billing.BalanceTx(ctx, tx, o.userID)
	if err != nil {
		return nil, 0, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, 0, err
	}
	o.Status = "paid"
	return o, bal, nil
}

// Fail marks an unpaid order failed (the user cancelled or the payment was declined).
func (s *Service) Fail(ctx context.Context, userID, orderID string) error {
	_, err := s.Pool.Exec(ctx, `
		UPDATE payment_orders SET status='failed' WHERE id=$1 AND user_id=$2 AND status='created'`, orderID, userID)
	return err
}

// ---------------------------------------------------------------- history

type Entry struct {
	Kind      string         `json:"kind"`
	Wallet    string         `json:"wallet"` // deposit or earnings
	Amount    int64          `json:"amount"`
	CreatedAt time.Time      `json:"created_at"`
	Meta      map[string]any `json:"meta"`
}

func (s *Service) History(ctx context.Context, userID string, limit int) ([]Entry, error) {
	// A paid call is charged by the minute: its minutes show as one line.
	rows, err := s.Pool.Query(ctx, `
		SELECT kind, wallet, sum(amount), max(created_at),
		       (array_agg(metadata ORDER BY id DESC))[1] || jsonb_build_object('minutes', count(*))
		FROM ledger_entries
		WHERE user_id=$1
		GROUP BY kind, wallet, CASE WHEN kind IN ('talk_charge','talk_earning') THEN call_id::text ELSE id::text END
		ORDER BY max(id) DESC LIMIT $2`, userID, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Entry{}
	for rows.Next() {
		var e Entry
		if err := rows.Scan(&e.Kind, &e.Wallet, &e.Amount, &e.CreatedAt, &e.Meta); err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

// ---------------------------------------------------------------- gifts

type SentGift struct {
	ID      string `json:"id"`
	GiftID  string `json:"gift_id"`
	Emoji   string `json:"emoji"`
	Price   int64  `json:"price"`
	Net     int64  `json:"net"` // what the receiver will get when the call ends
	Balance int64  `json:"-"`   // sender's balance after paying
}

// SendGift charges the sender now; the receiver is credited when the call ends.
func (s *Service) SendGift(ctx context.Context, callID, fromID, toID, giftID string) (*SentGift, error) {
	if !s.Cfg().Enabled || !s.Cfg().Gifts.Enabled {
		return nil, ErrDisabled
	}
	g, ok := s.Cfg().Gifts.Find(giftID)
	if !ok {
		return nil, ErrUnknownGift
	}
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	bal, err := billing.BalanceTx(ctx, tx, fromID)
	if err != nil {
		return nil, err
	}
	if bal < g.Price {
		return nil, ErrInsufficientFunds
	}
	cutBps := s.Cfg().Gifts.PlatformCutBps
	sg := &SentGift{ID: newUUID(), GiftID: g.ID, Emoji: g.Emoji, Price: g.Price}
	sg.Net, _ = Split(g.Price, cutBps)
	if _, err := tx.Exec(ctx, `
		INSERT INTO gifts (id, call_id, from_user, to_user, gift_id, emoji, price, cut_bps)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8)`, sg.ID, callID, fromID, toID, g.ID, g.Emoji, g.Price, cutBps); err != nil {
		return nil, err
	}
	if err := billing.Post(ctx, tx, fromID, &callID, "gift_sent", -g.Price, "gift:"+sg.ID+":sent",
		map[string]any{"gift_id": g.ID, "emoji": g.Emoji, "to": toID}); err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	sg.Balance = bal - g.Price
	return sg, nil
}

// ChatGift is the catalog gift with this id, while gifts are on.
func (s *Service) ChatGift(id string) (Gift, error) {
	if !s.Cfg().Enabled || !s.Cfg().Gifts.Enabled {
		return Gift{}, ErrDisabled
	}
	g, ok := s.Cfg().Gifts.Find(id)
	if !ok {
		return Gift{}, ErrUnknownGift
	}
	return g, nil
}

// SendChatGift sends a gift outside a call (in a friend chat): the sender
// pays and the receiver is credited, minus the cut, at once. inTx runs in
// the same transaction (it stores the chat message), so either all of it
// happens or none.
func (s *Service) SendChatGift(ctx context.Context, fromID, toID, giftID string, inTx func(pgx.Tx, *SentGift) error) (*SentGift, error) {
	if !s.Cfg().Enabled || !s.Cfg().Gifts.Enabled {
		return nil, ErrDisabled
	}
	g, ok := s.Cfg().Gifts.Find(giftID)
	if !ok {
		return nil, ErrUnknownGift
	}
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	bal, err := billing.BalanceTx(ctx, tx, fromID)
	if err != nil {
		return nil, err
	}
	if bal < g.Price {
		return nil, ErrInsufficientFunds
	}
	cutBps := s.Cfg().Gifts.PlatformCutBps
	sg := &SentGift{ID: newUUID(), GiftID: g.ID, Emoji: g.Emoji, Price: g.Price}
	net, cut := Split(g.Price, cutBps)
	sg.Net = net
	if _, err := tx.Exec(ctx, `
		INSERT INTO gifts (id, from_user, to_user, gift_id, emoji, price, cut_bps, status, net, settled_at)
		VALUES ($1, $2, $3, $4, $5, $6, $7, 'settled', $8, now())`,
		sg.ID, fromID, toID, g.ID, g.Emoji, g.Price, cutBps, net); err != nil {
		return nil, err
	}
	if err := billing.Post(ctx, tx, fromID, nil, "gift_sent", -g.Price, "gift:"+sg.ID+":sent",
		map[string]any{"gift_id": g.ID, "emoji": g.Emoji, "to": toID, "chat": true}); err != nil {
		return nil, err
	}
	if net > 0 {
		if err := billing.Post(ctx, tx, toID, nil, "gift_earning", net, "gift:"+sg.ID+":earn",
			map[string]any{"gift_id": g.ID, "emoji": g.Emoji, "from": fromID, "gross": g.Price, "cut": cut, "chat": true}); err != nil {
			return nil, err
		}
	}
	if inTx != nil {
		if err := inTx(tx, sg); err != nil {
			return nil, err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	sg.Balance = bal - g.Price
	return sg, nil
}

// CallTotals is one user's gift activity in a settled call.
type CallTotals struct {
	Received int   `json:"gifts_received"`
	Earned   int64 `json:"gifts_earned"` // shown in full: the gifts' price (the wallet gets it minus the cut)
	Sent     int   `json:"gifts_sent"`
	Spent    int64 `json:"gifts_spent"`
}

// SettleCall credits every pending gift of a call to its receiver, minus the
// platform cut. Safe to run more than once.
func (s *Service) SettleCall(ctx context.Context, callID string) (map[string]*CallTotals, error) {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	rows, err := tx.Query(ctx, `
		SELECT id, from_user, to_user, gift_id, emoji, price, cut_bps FROM gifts
		WHERE call_id=$1 AND status='pending' ORDER BY created_at FOR UPDATE`, callID)
	if err != nil {
		return nil, err
	}
	type pending struct {
		id, from, to, giftID, emoji string
		price, cutBps               int64
	}
	var ps []pending
	for rows.Next() {
		var p pending
		if err := rows.Scan(&p.id, &p.from, &p.to, &p.giftID, &p.emoji, &p.price, &p.cutBps); err != nil {
			rows.Close()
			return nil, err
		}
		ps = append(ps, p)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, err
	}
	totals := map[string]*CallTotals{}
	get := func(uid string) *CallTotals {
		if totals[uid] == nil {
			totals[uid] = &CallTotals{}
		}
		return totals[uid]
	}
	for _, p := range ps {
		net, cut := Split(p.price, p.cutBps)
		if net > 0 {
			if err := billing.Post(ctx, tx, p.to, &callID, "gift_earning", net, "gift:"+p.id+":earn",
				map[string]any{"gift_id": p.giftID, "emoji": p.emoji, "from": p.from, "gross": p.price, "cut": cut}); err != nil {
				return nil, err
			}
		}
		if _, err := tx.Exec(ctx, `UPDATE gifts SET status='settled', net=$2, settled_at=now() WHERE id=$1`, p.id, net); err != nil {
			return nil, err
		}
		r := get(p.to)
		r.Received++
		r.Earned += p.price
		sd := get(p.from)
		sd.Sent++
		sd.Spent += p.price
	}
	return totals, tx.Commit(ctx)
}

// SettleOrphans settles gifts left pending by calls that ended while the
// server was down (no call survives a restart).
func (s *Service) SettleOrphans(ctx context.Context) (int, error) {
	// Calls still active were restored by the call manager and settle when they end.
	rows, err := s.Pool.Query(ctx, `
		SELECT DISTINCT g.call_id FROM gifts g JOIN calls c ON c.id = g.call_id
		WHERE g.status='pending' AND c.status <> 'active'`)
	if err != nil {
		return 0, err
	}
	var ids []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return 0, err
		}
		ids = append(ids, id)
	}
	rows.Close()
	for _, id := range ids {
		if _, err := s.SettleCall(ctx, id); err != nil {
			return 0, err
		}
	}
	return len(ids), nil
}

func newUUID() string {
	b := make([]byte, 16)
	_, _ = randRead(b)
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:])
}
