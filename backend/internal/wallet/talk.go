package wallet

import (
	"context"
	"fmt"

	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
)

// Minute is the outcome of charging one minute of a paid call.
type Minute struct {
	Balance int64 // payer's balance after this minute
	Earned  int64 // shown to the person called: the full rate (the cut is only in the ledger)
}

// ChargeMinute charges minute n (1-based) of a paid call: the payer pays
// rate, the host gets it minus the platform cut. Charging a minute twice
// (a retry, or after a restart) changes nothing. ErrInsufficientFunds means
// the payer can't pay this minute and the call should end.
func (s *Service) ChargeMinute(ctx context.Context, callID, payer, host string, rate int64, n int) (Minute, error) {
	var out Minute
	key := fmt.Sprintf("talk:%s:%d", callID, n)
	err := pgx.BeginFunc(ctx, s.Pool, func(tx pgx.Tx) error {
		bal, err := billing.BalanceTx(ctx, tx, payer)
		if err != nil {
			return err
		}
		net, cut := Split(rate, s.Cfg().Talk.PlatformCutBps)
		var done bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM ledger_entries WHERE idempotency_key=$1)`,
			key+":charge").Scan(&done); err != nil {
			return err
		}
		if done {
			out = Minute{Balance: bal, Earned: rate}
			return nil
		}
		if bal < rate {
			return ErrInsufficientFunds
		}
		meta := map[string]any{"minute": n, "rate_per_minute": rate}
		if err := billing.Post(ctx, tx, payer, &callID, "talk_charge", -rate, key+":charge",
			with(meta, "to", host)); err != nil {
			return err
		}
		if net > 0 {
			if err := billing.Post(ctx, tx, host, &callID, "talk_earning", net, key+":earn",
				with(with(meta, "from", payer), "cut", cut)); err != nil {
				return err
			}
		}
		out = Minute{Balance: bal - rate, Earned: rate}
		return nil
	})
	return out, err
}

// TalkTotals is what each person paid or earned for talk time in one call.
// Earnings are shown in full (the rate paid), before the platform cut.
func (s *Service) TalkTotals(ctx context.Context, callID string) (map[string]map[string]any, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT user_id, kind, -sum(amount) FILTER (WHERE kind='talk_charge'),
		       sum((metadata->>'rate_per_minute')::bigint) FILTER (WHERE kind='talk_earning'), count(*)
		FROM ledger_entries WHERE call_id=$1 AND kind IN ('talk_charge','talk_earning')
		GROUP BY user_id, kind`, callID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]map[string]any{}
	for rows.Next() {
		var uid, kind string
		var spent, earned *int64
		var minutes int
		if err := rows.Scan(&uid, &kind, &spent, &earned, &minutes); err != nil {
			return nil, err
		}
		if out[uid] == nil {
			out[uid] = map[string]any{}
		}
		if kind == "talk_charge" {
			out[uid]["talk_spent"], out[uid]["talk_minutes"] = *spent, minutes
		} else {
			out[uid]["talk_earned"], out[uid]["talk_minutes"] = *earned, minutes
		}
	}
	return out, rows.Err()
}

func with(m map[string]any, k string, v any) map[string]any {
	out := make(map[string]any, len(m)+1)
	for a, b := range m {
		out[a] = b
	}
	out[k] = v
	return out
}
