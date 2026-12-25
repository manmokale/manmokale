package auth

import (
	"context"
	"errors"
	"sync"

	"github.com/jackc/pgx/v5/pgxpool"
)

// ErrSuspended: the token is fine but the account is suspended or banned.
var ErrSuspended = errors.New("account_suspended")

// Blocklist is the accounts that may not use the app (status not active),
// held in memory so every request can check it for free.
type Blocklist struct {
	mu  sync.RWMutex
	ids map[string]struct{}
}

func NewBlocklist() *Blocklist { return &Blocklist{ids: map[string]struct{}{}} }

// Load reads the suspended and banned accounts.
func (b *Blocklist) Load(ctx context.Context, pool *pgxpool.Pool) error {
	rows, err := pool.Query(ctx, `SELECT id FROM users WHERE status <> 'active'`)
	if err != nil {
		return err
	}
	defer rows.Close()
	ids := map[string]struct{}{}
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return err
		}
		ids[id] = struct{}{}
	}
	if err := rows.Err(); err != nil {
		return err
	}
	b.mu.Lock()
	b.ids = ids
	b.mu.Unlock()
	return nil
}

// Set blocks or unblocks id.
func (b *Blocklist) Set(id string, blocked bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if blocked {
		b.ids[id] = struct{}{}
	} else {
		delete(b.ids, id)
	}
}

func (b *Blocklist) Has(id string) bool {
	if b == nil {
		return false
	}
	b.mu.RLock()
	defer b.mu.RUnlock()
	_, ok := b.ids[id]
	return ok
}
