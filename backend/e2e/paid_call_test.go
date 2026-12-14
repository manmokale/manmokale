//go:build e2e

package e2e

import (
	"context"
	"math/rand"
	"testing"
	"time"

	"github.com/coder/websocket/wsjson"
)

// topup adds money to u's wallet through the dummy gateway.
func topup(t *testing.T, u *user, amount int64) {
	t.Helper()
	var o struct {
		OrderID string `json:"order_id"`
	}
	if c := call(t, "POST", "/v1/wallet/orders", u.token, map[string]any{"amount": amount}, &o); c != 201 {
		t.Fatalf("create order: %d", c)
	}
	var pay struct {
		PaymentID string `json:"payment_id"`
		Signature string `json:"signature"`
	}
	if c := call(t, "POST", "/v1/payments/dummy/charge", u.token, map[string]any{"order_id": o.OrderID, "outcome": "success"}, &pay); c != 200 {
		t.Fatalf("charge: %d", c)
	}
}

// expectWithin is expect with a longer wait (a paid minute is a real minute).
func (u *user) expectWithin(t *testing.T, typ string, d time.Duration) map[string]any {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), d)
	defer cancel()
	for {
		var m map[string]any
		if err := wsjson.Read(ctx, u.ws, &m); err != nil {
			t.Fatalf("waiting for %s: %v", typ, err)
		}
		if m["type"] == typ {
			return m
		}
	}
}

// waitFor is expectWithin for a goroutine: nil if it doesn't come.
func waitFor(u *user, typ string, d time.Duration) map[string]any {
	ctx, cancel := context.WithTimeout(context.Background(), d)
	defer cancel()
	for {
		var m map[string]any
		if err := wsjson.Read(ctx, u.ws, &m); err != nil {
			return nil
		}
		if m["type"] == typ {
			return m
		}
	}
}

func num(m map[string]any, k string) int64 {
	f, _ := m[k].(float64)
	return int64(f)
}

// Someone with a public profile and a rate is called by a stranger from
// People: the caller pays each minute as it starts, the callee gets it minus
// the cut, and the call is cut when the caller can't pay the next minute.
func TestPaidCall(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	host := login(t, "female", []string{"mr"}, lat, lng)
	caller := login(t, "male", []string{"mr"}, lat, lng)
	defer host.ws.CloseNow()
	defer caller.ws.CloseNow()
	const rate = 1000 // ₹10/min

	// Not public yet: strangers can't ring.
	call(t, "PUT", "/v1/friends/calls", host.token, map[string]any{"open": true}, nil)
	caller.send(t, map[string]any{"type": "friend.call", "user_id": host.id})
	if e := caller.expect(t, "ring.error"); e["code"] != "not_friends" {
		t.Fatalf("private profile: %v", e)
	}

	// Rates are limited to the offered ones.
	if c := call(t, "PUT", "/v1/me/talk", host.token, map[string]any{"public_profile": true, "rate_per_minute": 1234}, nil); c != 400 {
		t.Fatalf("odd rate accepted: %d", c)
	}
	var me map[string]any
	if c := call(t, "PUT", "/v1/me/talk", host.token, map[string]any{
		"public_profile": true, "rate_per_minute": rate, "bio": "  Happy to listen  ",
	}, &me); c != 200 || me["public_profile"] != true || num(me, "rate_per_minute") != rate || me["bio"] != "Happy to listen" {
		t.Fatalf("set talk: %d %v", c, me)
	}

	// Listed on People, available, with the rate.
	var ppl struct {
		People []map[string]any `json:"people"`
	}
	call(t, "GET", "/v1/people", caller.token, nil, &ppl)
	var listed map[string]any
	for _, p := range ppl.People {
		if p["id"] == host.id {
			listed = p
		}
	}
	if listed == nil || listed["available"] != true || num(listed, "rate_per_minute") != rate || listed["friend"] != false {
		t.Fatalf("people: %v", listed)
	}

	// No money: refused before ringing.
	caller.send(t, map[string]any{"type": "friend.call", "user_id": host.id})
	if e := caller.expect(t, "ring.error"); e["code"] != "insufficient_balance" {
		t.Fatalf("no money: %v", e)
	}

	// Enough for exactly one minute.
	topup(t, caller, rate)
	caller.send(t, map[string]any{"type": "friend.call", "user_id": host.id})
	out := caller.expect(t, "ring.outgoing")
	in := host.expect(t, "ring.incoming")
	if num(out, "rate_per_minute") != rate || num(in, "rate_per_minute") != rate || in["friend"] != false {
		t.Fatalf("ring rate: %v / %v", out, in)
	}
	host.send(t, map[string]any{"type": "ring.accept", "ring_id": in["ring_id"]})
	mc := caller.expect(t, "match.found")
	mh := host.expect(t, "match.found")
	if mc["i_pay"] != true || mh["i_pay"] != false || num(mc, "rate_per_minute") != rate {
		t.Fatalf("match: %v / %v", mc, mh)
	}
	callID := mc["call_id"].(string)
	caller.send(t, map[string]any{"type": "call.connected", "call_id": callID})

	// Minute 1 is charged as audio connects.
	bc := caller.expect(t, "call.billing")
	bh := host.expect(t, "call.billing")
	if num(bc, "minutes") != 1 || num(bc, "balance") != 0 {
		t.Fatalf("caller billing: %v", bc)
	}
	// The call shows the host the full rate; the wallet gets it minus the cut.
	if num(bh, "minutes") != 1 || num(bh, "earned") != rate {
		t.Fatalf("host billing: %v", bh)
	}

	// Minute 2 can't be paid: the call is cut a minute after it started.
	// Both sockets are read meanwhile, so they answer the server's pings.
	hostEnded := make(chan map[string]any, 1)
	go func() { hostEnded <- waitFor(host, "call.ended", 75*time.Second) }()
	ec := caller.expectWithin(t, "call.ended", 75*time.Second)
	eh := <-hostEnded
	if ec["reason"] != "balance_exhausted" || num(ec, "talk_spent") != rate || num(ec, "talk_minutes") != 1 {
		t.Fatalf("caller ended: %v", ec)
	}
	if num(eh, "talk_earned") != rate || num(eh, "talk_minutes") != 1 {
		t.Fatalf("host ended: %v", eh)
	}
	if d := num(ec, "duration_seconds"); d < 59 || d > 62 {
		t.Fatalf("duration %d, want about 60", d)
	}
	if b := balance(t, caller); b != 0 {
		t.Fatalf("caller balance %d", b)
	}
	if b := balance(t, host); b != 700 {
		t.Fatalf("host balance %d", b)
	}

	// History shows the call as one line per person.
	var w struct {
		History []struct {
			Kind   string         `json:"kind"`
			Amount int64          `json:"amount"`
			Meta   map[string]any `json:"meta"`
		} `json:"history"`
	}
	call(t, "GET", "/v1/wallet", host.token, nil, &w)
	if len(w.History) != 1 || w.History[0].Kind != "talk_earning" || w.History[0].Amount != 700 {
		t.Fatalf("host history: %+v", w.History)
	}

	// Free again: no charge.
	call(t, "PUT", "/v1/me/talk", host.token, map[string]any{"public_profile": true, "rate_per_minute": 0}, nil)
	caller.send(t, map[string]any{"type": "friend.call", "user_id": host.id})
	out = caller.expect(t, "ring.outgoing")
	if num(out, "rate_per_minute") != 0 {
		t.Fatalf("free ring: %v", out)
	}
	caller.send(t, map[string]any{"type": "ring.cancel", "ring_id": out["ring_id"]})
	host.expect(t, "ring.ended")
}
