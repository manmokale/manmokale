//go:build e2e

package e2e

import (
	"context"
	"math/rand"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
)

// Needs the server started with BILLING_ENABLED=true and E2E_DATABASE_URL pointing at its DB.
func TestBillingSettlement(t *testing.T) {
	dbURL := os.Getenv("E2E_DATABASE_URL")
	if dbURL == "" {
		t.Skip("E2E_DATABASE_URL not set")
	}
	ctx := context.Background()
	db, err := pgx.Connect(ctx, dbURL)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close(ctx)

	lat, lng := -30+rand.Float64()*10, 20+rand.Float64()*10
	boy := login(t, "male", []string{"en"}, lat, lng)
	girl := login(t, "female", []string{"en"}, lat, lng)
	defer boy.ws.CloseNow()
	defer girl.ws.CloseNow()

	// Broke users can't search.
	boy.send(t, map[string]any{"type": "match.request", "want": "female"})
	if m := readAny(t, boy); m["type"] != "match.error" || m["code"] != "insufficient_balance" {
		t.Fatalf("expected insufficient_balance, got %v", m)
	}

	// Top up ₹50, and make the girl an eligible earner.
	if _, err := db.Exec(ctx, `INSERT INTO wallets (user_id, balance) VALUES ($1, 5000)`, boy.id); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(ctx, `INSERT INTO user_talk_stats (user_id, total_seconds, long_calls_count, earner_eligible_at)
		VALUES ($1, 40000, 3, now())`, girl.id); err != nil {
		t.Fatal(err)
	}

	boy.send(t, map[string]any{"type": "match.request", "want": "female"})
	boy.expect(t, "match.searching")
	time.Sleep(50 * time.Millisecond)
	girl.send(t, map[string]any{"type": "match.request", "want": "male"})
	found := boy.expect(t, "match.found")
	girl.expect(t, "match.found")
	if found["max_seconds"].(float64) != 600 { // 5000 / 500 per min = 10 min
		t.Fatalf("max_seconds = %v", found["max_seconds"])
	}
	id := found["call_id"].(string)
	girl.send(t, map[string]any{"type": "call.connected", "call_id": id})
	boy.expect(t, "call.started")
	time.Sleep(1100 * time.Millisecond)
	boy.send(t, map[string]any{"type": "call.end", "call_id": id})
	boy.expect(t, "call.ended")

	var boyBal, girlBal int64
	_ = db.QueryRow(ctx, `SELECT balance FROM wallets WHERE user_id=$1`, boy.id).Scan(&boyBal)
	_ = db.QueryRow(ctx, `SELECT earnings FROM wallets WHERE user_id=$1`, girl.id).Scan(&girlBal)
	// 1 billable minute = 500 charged, 30% = 150 earned.
	if boyBal != 4500 || girlBal != 150 {
		t.Fatalf("balances boy=%d girl=%d", boyBal, girlBal)
	}
	var n int
	_ = db.QueryRow(ctx, `SELECT count(*) FROM ledger_entries WHERE call_id=$1`, id).Scan(&n)
	if n != 2 {
		t.Fatalf("ledger entries = %d", n)
	}
}

func readAny(t *testing.T, u *user) map[string]any {
	t.Helper()
	for {
		m := u.expectAny(t)
		if m["type"] != "match.searching" {
			return m
		}
	}
}
