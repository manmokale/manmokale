//go:build e2e

package e2e

import (
	"math/rand"
	"testing"
)

// openCalls switches on "take calls" (with a public profile: anyone can ring).
func openCalls(t *testing.T, u *user, rate int64) {
	t.Helper()
	if c := call(t, "PUT", "/v1/me/talk", u.token, map[string]any{"public_profile": true, "rate_per_minute": rate}, nil); c != 200 {
		t.Fatalf("talk: %d", c)
	}
	if c := call(t, "PUT", "/v1/friends/calls", u.token, map[string]any{"open": true}, nil); c != 200 && c != 204 {
		t.Fatalf("open calls: %d", c)
	}
}

// Find someone with no other searcher around finds people ready to receive
// calls: a free one is rung at once; for a paid one the searcher confirms
// first. Declined, skipped or missed, the search goes on without them.
func TestSearchFindsReceivers(t *testing.T) {
	// Far from the other tests, and "nearby" only: nobody else qualifies.
	lat, lng := 45+rand.Float64()*10, 60+rand.Float64()*5
	free := login(t, "female", []string{"mr"}, lat, lng)
	paid := login(t, "female", []string{"mr"}, lat, lng)
	boy := login(t, "male", []string{"mr"}, lat, lng)
	defer free.ws.CloseNow()
	defer paid.ws.CloseNow()
	defer boy.ws.CloseNow()
	openCalls(t, free, 0)
	openCalls(t, paid, 1000) // ₹10/min
	search := map[string]any{"type": "match.request", "want": "female", "languages": []string{"mr"}, "max_distance_km": 5}

	// The free receiver rings at once, without asking the searcher.
	boy.send(t, search)
	boy.expect(t, "match.searching")
	out := boy.expect(t, "ring.outgoing")
	if out["matched"] != true || out["peer"].(map[string]any)["id"] != free.id || num(out, "rate_per_minute") != 0 {
		t.Fatalf("ring.outgoing: %v", out)
	}
	in := free.expect(t, "ring.incoming")
	if in["matched"] != true || in["from"].(map[string]any)["id"] != boy.id {
		t.Fatalf("ring.incoming: %v", in)
	}
	// She declines: he keeps searching, and the paid one is offered (he can't
	// afford a minute yet, so first top up and search again).
	free.send(t, map[string]any{"type": "ring.decline", "ring_id": in["ring_id"]})
	if e := boy.expect(t, "ring.ended"); e["reason"] != "declined" {
		t.Fatalf("ring.ended: %v", e)
	}
	boy.expect(t, "match.searching")
	boy.send(t, map[string]any{"type": "match.cancel"})
	boy.expect(t, "match.cancelled")
	topup(t, boy, 5000)

	boy.send(t, search)
	boy.expect(t, "match.searching")
	// The free one ranks first again (a new search forgets who said no).
	in = free.expect(t, "ring.incoming")
	free.send(t, map[string]any{"type": "ring.decline", "ring_id": in["ring_id"]})
	off := boy.expect(t, "match.offer")
	if off["peer"].(map[string]any)["id"] != paid.id || num(off, "rate_per_minute") != 1000 {
		t.Fatalf("match.offer: %v", off)
	}
	// Skip: back to searching, with nobody left to offer.
	boy.send(t, map[string]any{"type": "match.offer_decline", "offer_id": off["offer_id"]})
	boy.expect(t, "match.searching")
	boy.send(t, map[string]any{"type": "match.cancel"})
	boy.expect(t, "match.cancelled")

	// Accept the offer: she's rung at her rate, picks up, and it's a paid call.
	boy.send(t, search)
	in = free.expect(t, "ring.incoming")
	free.send(t, map[string]any{"type": "ring.decline", "ring_id": in["ring_id"]})
	off = boy.expect(t, "match.offer")
	boy.send(t, map[string]any{"type": "match.offer_accept", "offer_id": off["offer_id"]})
	out = boy.expect(t, "ring.outgoing")
	if out["matched"] != true || num(out, "rate_per_minute") != 1000 {
		t.Fatalf("paid ring.outgoing: %v", out)
	}
	in = paid.expect(t, "ring.incoming")
	if num(in, "rate_per_minute") != 1000 {
		t.Fatalf("paid ring.incoming: %v", in)
	}
	paid.send(t, map[string]any{"type": "ring.accept", "ring_id": in["ring_id"]})
	found := boy.expect(t, "match.found")
	if found["i_pay"] != true || num(found, "rate_per_minute") != 1000 {
		t.Fatalf("match.found: %v", found)
	}
	paid.expect(t, "match.found")
	boy.send(t, map[string]any{"type": "call.end", "call_id": found["call_id"]})
	boy.expect(t, "call.ended")

	// Cancelling while the receiver's phone rings ends the search.
	free2 := login(t, "female", []string{"mr"}, lat, lng)
	defer free2.ws.CloseNow()
	openCalls(t, free2, 0)
	boy.send(t, search)
	var ring map[string]any
	for ring == nil {
		// free declined earlier searches but this is a new one: whoever rings.
		m := boy.expectAny(t)
		switch m["type"] {
		case "ring.outgoing":
			ring = m
		case "match.offer":
			boy.send(t, map[string]any{"type": "match.offer_decline", "offer_id": m["offer_id"]})
		}
	}
	boy.send(t, map[string]any{"type": "match.cancel"})
	if e := boy.expect(t, "ring.ended"); e["reason"] != "cancelled" {
		t.Fatalf("cancel while ringing: %v", e)
	}
	boy.expect(t, "match.cancelled")
}
