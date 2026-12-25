package wallet

import (
	"context"

	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
)

// RoomPriceAllowed reports whether a room can charge this: a one-time fee
// is one of the paid-media prices, a per-minute fee one of the talk rates.
func (s *Service) RoomPriceAllowed(kind string, fee int64) bool {
	c := s.Cfg()
	switch kind {
	case "free":
		return fee == 0
	case "once":
		return c.Enabled && c.Media.Enabled && c.MediaPriceAllowed(fee) && fee > 0
	case "minute":
		return c.Enabled && c.Talk.Enabled && c.Talk.Allowed(fee) && fee > 0
	}
	return false
}

// ChargeRoom charges payer amount to be in host's room (a one-time fee, or
// one minute), and credits the host at once, minus the talk cut. key makes
// it happen once: charging the same key again changes nothing and returns
// the balance. ErrInsufficientFunds: they can't pay it.
func (s *Service) ChargeRoom(ctx context.Context, roomID, payer, host string, amount int64, key string) (int64, error) {
	if !s.Cfg().Enabled {
		return 0, ErrDisabled
	}
	if amount <= 0 {
		return 0, ErrBadAmount
	}
	var bal int64
	err := pgx.BeginFunc(ctx, s.Pool, func(tx pgx.Tx) error {
		var err error
		if bal, err = billing.BalanceTx(ctx, tx, payer); err != nil {
			return err
		}
		var done bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM ledger_entries WHERE idempotency_key=$1)`,
			key+":fee").Scan(&done); err != nil {
			return err
		}
		if done {
			return nil
		}
		if bal < amount {
			return ErrInsufficientFunds
		}
		net, cut := Split(amount, s.Cfg().Talk.PlatformCutBps)
		meta := map[string]any{"room_id": roomID}
		if err := billing.Post(ctx, tx, payer, nil, "room_fee", -amount, key+":fee", with(meta, "to", host)); err != nil {
			return err
		}
		if net > 0 {
			if err := billing.Post(ctx, tx, host, nil, "room_earning", net, key+":earn",
				with(with(meta, "from", payer), "cut", cut)); err != nil {
				return err
			}
		}
		bal -= amount
		return nil
	})
	return bal, err
}
