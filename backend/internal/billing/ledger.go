package billing

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/pavanyewale/manmokale/backend/internal/live"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// Ledger reads wallets and writes ledger entries.
type Ledger struct {
	Cfg  *live.Value[Config]
	Pool *pgxpool.Pool
}

// Wallets: money added sits in the deposit wallet and pays for everything;
// what others pay you (minus the platform cut) sits in the earnings wallet,
// which can only be withdrawn.
const (
	Deposit  = "deposit"
	Earnings = "earnings"
)

// WalletOf says which wallet entries of a kind move: earnings, withdrawals
// and returned withdrawals the earnings wallet, everything else the deposit.
func WalletOf(kind string) string {
	switch kind {
	case "call_earning", "gift_earning", "talk_earning", "media_earning", "story_earning", "room_earning", "payout", "payout_reversal":
		return Earnings
	}
	return Deposit
}

// column is the wallets column holding a wallet's balance.
func column(wallet string) string {
	if wallet == Earnings {
		return "earnings"
	}
	return "balance"
}

// Balance is the deposit wallet: what calls, gifts and paid media are paid from.
func (l *Ledger) Balance(ctx context.Context, userID string) (int64, error) {
	var bal int64
	err := l.Pool.QueryRow(ctx, `SELECT balance FROM wallets WHERE user_id=$1`, userID).Scan(&bal)
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, nil
	}
	return bal, err
}

// Authorize checks a user may start a call and returns their max call length (0 = unlimited).
func (l *Ledger) Authorize(ctx context.Context, userID, gender string) (int64, error) {
	if !l.Cfg.Get().Enabled || !l.Cfg.Get().IsPayer(gender) {
		return 0, nil
	}
	bal, err := l.Balance(ctx, userID)
	if err != nil {
		return 0, err
	}
	return l.Cfg.Get().MaxCallSeconds(gender, bal)
}

// Balances returns both wallets: deposit and earnings.
func (l *Ledger) Balances(ctx context.Context, userID string) (deposit, earnings int64, err error) {
	err = l.Pool.QueryRow(ctx, `SELECT balance, earnings FROM wallets WHERE user_id=$1`, userID).Scan(&deposit, &earnings)
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, 0, nil
	}
	return deposit, earnings, err
}

// EarningsTx reads the earnings wallet under row lock (for a withdrawal).
func EarningsTx(ctx context.Context, tx pgx.Tx, userID string) (int64, error) {
	var bal int64
	err := tx.QueryRow(ctx, `SELECT earnings FROM wallets WHERE user_id=$1 FOR UPDATE`, userID).Scan(&bal)
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, nil
	}
	return bal, err
}

// BalanceTx reads the deposit balance under row lock inside a settlement transaction.
func BalanceTx(ctx context.Context, tx pgx.Tx, userID string) (int64, error) {
	var bal int64
	err := tx.QueryRow(ctx, `SELECT balance FROM wallets WHERE user_id=$1 FOR UPDATE`, userID).Scan(&bal)
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, nil
	}
	return bal, err
}

// Post applies one entry: append to the ledger and move the balance of the
// wallet its kind belongs to (WalletOf). The idempotency key makes a retried
// settlement a no-op.
func Post(ctx context.Context, tx pgx.Tx, userID string, callID *string, kind string, amount int64, key string, meta map[string]any) error {
	if meta == nil {
		meta = map[string]any{}
	}
	mb, _ := json.Marshal(meta)
	wallet := WalletOf(kind)
	col := column(wallet) // a constant column name, never user input
	// Create the row first, then move it: an upsert would check the proposed
	// row (a debit alone) against wallets_earnings_check and fail.
	if _, err := tx.Exec(ctx, `INSERT INTO wallets (user_id) VALUES ($1) ON CONFLICT (user_id) DO NOTHING`, userID); err != nil {
		return fmt.Errorf("create wallet: %w", err)
	}
	var balance int64
	err := tx.QueryRow(ctx, `
		UPDATE wallets SET `+col+` = `+col+` + $2, updated_at = now() WHERE user_id = $1
		RETURNING `+col, userID, amount).Scan(&balance)
	if err != nil {
		return fmt.Errorf("update wallet: %w", err)
	}
	tag, err := tx.Exec(ctx, `
		INSERT INTO ledger_entries (user_id, call_id, kind, wallet, amount, balance_after, idempotency_key, metadata)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
		ON CONFLICT (idempotency_key) DO NOTHING`, userID, callID, kind, wallet, amount, balance, key, mb)
	if err != nil {
		return fmt.Errorf("insert ledger: %w", err)
	}
	if tag.RowsAffected() == 0 {
		// Already applied: undo the wallet change made above.
		_, err = tx.Exec(ctx, `UPDATE wallets SET `+col+` = `+col+` - $2 WHERE user_id=$1`, userID, amount)
		return err
	}
	return nil
}
