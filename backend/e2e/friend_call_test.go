//go:build e2e

package e2e

import (
	"math/rand"
	"testing"
	"time"
)

// befriend makes a and b friends through a call, as the app does.
func befriend(t *testing.T, a, b *user) {
	t.Helper()
	a.send(t, map[string]any{"type": "match.request", "want": "female"})
	a.expect(t, "match.searching")
	time.Sleep(100 * time.Millisecond)
	b.send(t, map[string]any{"type": "match.request", "want": "male"})
	callID := a.expect(t, "match.found")["call_id"].(string)
	b.expect(t, "match.found")
	a.send(t, map[string]any{"type": "call.connected", "call_id": callID})
	a.expect(t, "call.started")
	b.expect(t, "call.started")
	a.send(t, map[string]any{"type": "friend.request", "call_id": callID})
	a.expect(t, "friend.status")
	b.send(t, map[string]any{"type": "friend.request", "call_id": callID})
	if s := b.expect(t, "friend.status"); s["status"] != "friends" {
		t.Fatalf("befriend: %v", s)
	}
	a.send(t, map[string]any{"type": "call.end", "call_id": callID})
	a.expect(t, "call.ended")
	b.expect(t, "call.ended")
}

// A friend who switched on "friends can call me" can be called directly:
// declined, cancelled and accepted calls; nobody else can ring them.
func TestFriendCall(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	boy := login(t, "male", []string{"mr"}, lat, lng)
	girl := login(t, "female", []string{"mr"}, lat, lng)
	setPublic(t, girl, false) // a stranger could ring a public profile
	stranger := login(t, "male", []string{"mr"}, lat, lng)
	defer boy.ws.CloseNow()
	defer girl.ws.CloseNow()
	defer stranger.ws.CloseNow()
	befriend(t, boy, girl)

	refused := func(u *user, to, code string) {
		t.Helper()
		u.send(t, map[string]any{"type": "friend.call", "user_id": to})
		if e := u.expect(t, "ring.error"); e["code"] != code {
			t.Fatalf("want %s, got %v", code, e)
		}
	}
	// Off by default.
	refused(boy, girl.id, "ring_unavailable")

	var on map[string]any
	if c := call(t, "PUT", "/v1/friends/calls", girl.token, map[string]any{"open": true}, &on); c != 200 || on["open"] != true {
		t.Fatalf("switch on: %d %v", c, on)
	}
	if e := boy.expect(t, "friend.calls"); e["user_id"] != girl.id || e["open"] != true {
		t.Fatalf("friend.calls: %v", e)
	}
	var l struct {
		CallsOpen bool `json:"calls_open"`
		Friends   []struct {
			ID        string `json:"id"`
			CallsOpen bool   `json:"calls_open"`
		} `json:"friends"`
	}
	call(t, "GET", "/v1/friends", boy.token, nil, &l)
	if l.CallsOpen || len(l.Friends) != 1 || !l.Friends[0].CallsOpen {
		t.Fatalf("boy's list: %+v", l)
	}

	// Only friends can ring.
	refused(stranger, girl.id, "not_friends")

	// Declined.
	boy.send(t, map[string]any{"type": "friend.call", "user_id": girl.id})
	ringID := boy.expect(t, "ring.outgoing")["ring_id"].(string)
	in := girl.expect(t, "ring.incoming")
	if in["ring_id"] != ringID || in["from"].(map[string]any)["id"] != boy.id {
		t.Fatalf("incoming: %v", in)
	}
	// The caller can't answer their own call.
	boy.send(t, map[string]any{"type": "ring.accept", "ring_id": ringID})
	if e := boy.expect(t, "ring.ended"); e["reason"] != "gone" {
		t.Fatalf("self-accept: %v", e)
	}
	girl.send(t, map[string]any{"type": "ring.decline", "ring_id": ringID})
	for _, u := range []*user{boy, girl} {
		if e := u.expect(t, "ring.ended"); e["reason"] != "declined" {
			t.Fatalf("declined: %v", e)
		}
	}

	// Cancelled by the caller.
	boy.send(t, map[string]any{"type": "friend.call", "user_id": girl.id})
	ringID = boy.expect(t, "ring.outgoing")["ring_id"].(string)
	girl.expect(t, "ring.incoming")
	boy.send(t, map[string]any{"type": "ring.cancel", "ring_id": ringID})
	if e := girl.expect(t, "ring.ended"); e["reason"] != "cancelled" {
		t.Fatalf("cancelled: %v", e)
	}
	boy.expect(t, "ring.ended")

	// Accepted: an ordinary call, the caller sends the offer.
	boy.send(t, map[string]any{"type": "friend.call", "user_id": girl.id})
	ringID = boy.expect(t, "ring.outgoing")["ring_id"].(string)
	girl.expect(t, "ring.incoming")
	girl.send(t, map[string]any{"type": "ring.accept", "ring_id": ringID})
	boy.expect(t, "ring.accepted")
	mb := boy.expect(t, "match.found")
	mg := girl.expect(t, "match.found")
	if mb["role"] != "caller" || mg["role"] != "callee" || mb["call_id"] != mg["call_id"] {
		t.Fatalf("match: %v / %v", mb, mg)
	}
	callID := mb["call_id"].(string)
	boy.send(t, map[string]any{"type": "call.connected", "call_id": callID})
	boy.expect(t, "call.started")
	girl.expect(t, "call.started")

	// Busy while talking.
	call(t, "PUT", "/v1/friends/calls", boy.token, map[string]any{"open": true}, nil)
	girl.send(t, map[string]any{"type": "friend.call", "user_id": boy.id})
	if e := girl.expect(t, "ring.error"); e["code"] != "already_in_call" {
		t.Fatalf("in call: %v", e)
	}

	boy.send(t, map[string]any{"type": "call.end", "call_id": callID})
	boy.expect(t, "call.ended")
	girl.expect(t, "call.ended")

	// Switched off again: refused.
	call(t, "PUT", "/v1/friends/calls", girl.token, map[string]any{"open": false}, nil)
	refused(boy, girl.id, "ring_unavailable")
}
