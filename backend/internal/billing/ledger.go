package billing

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// Ledger reads wallets and writes ledger entries.
type Ledger struct {
	Cfg  Config
	Pool *pgxpool.Pool
}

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
	if !l.Cfg.Enabled || !l.Cfg.IsPayer(gender) {
		return 0, nil
	}
	bal, err := l.Balance(ctx, userID)
	if err != nil {
		return 0, err
	}
	return l.Cfg.MaxCallSeconds(gender, bal)
}

// BalanceTx reads a balance under row lock inside a settlement transaction.
func BalanceTx(ctx context.Context, tx pgx.Tx, userID string) (int64, error) {
	var bal int64
	err := tx.QueryRow(ctx, `SELECT balance FROM wallets WHERE user_id=$1 FOR UPDATE`, userID).Scan(&bal)
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, nil
	}
	return bal, err
}

// Post applies one entry: append to the ledger and move the wallet balance.
// The idempotency key makes a retried settlement a no-op.
func Post(ctx context.Context, tx pgx.Tx, userID string, callID *string, kind string, amount int64, key string, meta map[string]any) error {
	if meta == nil {
		meta = map[string]any{}
	}
	mb, _ := json.Marshal(meta)
	var balance int64
	err := tx.QueryRow(ctx, `
		INSERT INTO wallets (user_id, balance) VALUES ($1, $2)
		ON CONFLICT (user_id) DO UPDATE SET balance = wallets.balance + EXCLUDED.balance, updated_at = now()
		RETURNING balance`, userID, amount).Scan(&balance)
	if err != nil {
		return fmt.Errorf("update wallet: %w", err)
	}
	tag, err := tx.Exec(ctx, `
		INSERT INTO ledger_entries (user_id, call_id, kind, amount, balance_after, idempotency_key, metadata)
		VALUES ($1, $2, $3, $4, $5, $6, $7)
		ON CONFLICT (idempotency_key) DO NOTHING`, userID, callID, kind, amount, balance, key, mb)
	if err != nil {
		return fmt.Errorf("insert ledger: %w", err)
	}
	if tag.RowsAffected() == 0 {
		// Already applied: undo the wallet change made above.
		_, err = tx.Exec(ctx, `UPDATE wallets SET balance = balance - $2 WHERE user_id=$1`, userID, amount)
		return err
	}
	return nil
}
