//go:build e2e

package e2e

import (
	"math/rand"
	"net/http"
	"testing"
)

type roomResp struct {
	Room struct {
		ID      string `json:"id"`
		FeeKind string `json:"fee_kind"`
		Fee     int64  `json:"fee"`
		Status  string `json:"status"`
		Members []struct {
			ID         string `json:"id"`
			Role       string `json:"role"`
			HandRaised bool   `json:"hand_raised"`
		} `json:"members"`
	} `json:"room"`
	URL     string `json:"url"`
	Token   string `json:"token"`
	Role    string `json:"role"`
	Balance *int64 `json:"balance"`
}

// Rooms: hosting, joining (free, one-time and per-minute fees), raising a
// hand, speakers, co-hosts, kicking, leaving and ending. LiveKit carries the media;
// here nobody connects to it, so this is the rules, not the sound.
func TestRooms(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	host := login(t, "female", []string{"mr"}, lat, lng)
	a := login(t, "male", []string{"mr"}, lat, lng)
	b := login(t, "male", []string{"mr"}, lat, lng)
	defer host.ws.CloseNow()
	defer a.ws.CloseNow()
	defer b.ws.CloseNow()

	create := func(u *user, body map[string]any) (int, roomResp) {
		var out roomResp
		return call(t, "POST", "/v1/rooms", u.token, body, &out), out
	}
	if c, _ := create(host, map[string]any{"title": "x"}); c == http.StatusServiceUnavailable {
		t.Skip("rooms are off on this server (no LiveKit)")
	}
	call(t, "POST", "/v1/rooms/"+mustRoom(t, host)+"/end", host.token, nil, nil) // the probe above made one

	// Bad rooms.
	if c, _ := create(host, map[string]any{"title": "  "}); c != http.StatusBadRequest {
		t.Fatalf("empty title: %d", c)
	}
	if c, _ := create(host, map[string]any{"title": "Paid", "fee_kind": "once", "fee": 1234}); c != http.StatusBadRequest {
		t.Fatalf("odd price: %d", c)
	}

	// A one-time fee room: 20 coins.
	const fee = 1000
	c, room := create(host, map[string]any{"title": "Evening chat", "fee_kind": "once", "fee": fee})
	if c != http.StatusCreated || room.Role != "host" || room.Token == "" || room.URL == "" {
		t.Fatalf("create: %d %+v", c, room)
	}
	id := room.Room.ID
	if c, _ := create(host, map[string]any{"title": "Second"}); c != http.StatusConflict {
		t.Fatalf("second room: %d", c)
	}
	var list struct {
		Rooms []struct {
			ID    string `json:"id"`
			Count int    `json:"count"`
		} `json:"rooms"`
	}
	call(t, "GET", "/v1/rooms", a.token, nil, &list)
	found := false
	for _, r := range list.Rooms {
		found = found || r.ID == id
	}
	if !found {
		t.Fatalf("room not listed: %+v", list)
	}

	join := func(u *user, fee int64) (int, roomResp) {
		var out roomResp
		return call(t, "POST", "/v1/rooms/"+id+"/join", u.token, map[string]any{"fee": fee}, &out), out
	}
	// The fee the app showed must match; no money: 402.
	if c, _ := join(a, 0); c != http.StatusConflict {
		t.Fatalf("join with the wrong fee: %d", c)
	}
	if c, _ := join(a, fee); c != http.StatusPaymentRequired {
		t.Fatalf("join without money: %d", c)
	}
	topup(t, a, 10000)
	hostBefore := earnings(t, host)
	c, j := join(a, fee)
	if c != 200 || j.Role != "listener" || j.Balance == nil || *j.Balance != 10000-fee || j.Token == "" {
		t.Fatalf("join: %d %+v", c, j)
	}
	if e := earnings(t, host); e != hostBefore+fee*7/10 {
		t.Fatalf("host earnings %d, want %d", e, hostBefore+fee*7/10)
	}
	host.expect(t, "room.updated")
	// Leaving and coming back costs nothing more.
	if c := call(t, "POST", "/v1/rooms/"+id+"/leave", a.token, nil, nil); c != http.StatusNoContent {
		t.Fatalf("leave: %d", c)
	}
	if c, j := join(a, fee); c != 200 || j.Balance != nil {
		t.Fatalf("rejoin: %d %+v", c, j)
	}
	if bal := balance(t, a); bal != 10000-fee {
		t.Fatalf("charged twice: %d", bal)
	}

	// Raising a hand; only the host makes speakers.
	if c := call(t, "POST", "/v1/rooms/"+id+"/hand", a.token, map[string]any{"up": true}, nil); c != http.StatusNoContent {
		t.Fatalf("hand: %d", c)
	}
	var got roomResp
	call(t, "GET", "/v1/rooms/"+id, a.token, nil, &got.Room)
	if len(got.Room.Members) != 2 || !got.Room.Members[1].HandRaised {
		t.Fatalf("hand not shown: %+v", got.Room.Members)
	}
	role := func(by *user, who, r string) int {
		return call(t, "POST", "/v1/rooms/"+id+"/members/"+who+"/role", by.token, map[string]any{"role": r}, nil)
	}
	if c := role(a, a.id, "speaker"); c != http.StatusForbidden {
		t.Fatalf("listener made themselves speaker: %d", c)
	}
	if c := role(host, a.id, "speaker"); c != http.StatusNoContent {
		t.Fatalf("make speaker: %d", c)
	}
	if e := a.expect(t, "room.role"); e["role"] != "speaker" {
		t.Fatalf("role event: %v", e)
	}
	got = roomResp{}
	call(t, "GET", "/v1/rooms/"+id, a.token, nil, &got.Room)
	if got.Room.Members[1].Role != "speaker" || got.Room.Members[1].HandRaised {
		t.Fatalf("speaker not shown: %+v", got.Room.Members)
	}
	// A speaker steps down themselves.
	if c := role(a, a.id, "listener"); c != http.StatusNoContent {
		t.Fatalf("step down: %d", c)
	}

	// Kicked: out, and can't come back.
	if c := call(t, "POST", "/v1/rooms/"+id+"/members/"+a.id+"/kick", a.token, nil, nil); c != http.StatusForbidden {
		t.Fatalf("listener kicked someone: %d", c)
	}
	if c := call(t, "POST", "/v1/rooms/"+id+"/members/"+a.id+"/kick", host.token, nil, nil); c != http.StatusNoContent {
		t.Fatalf("kick: %d", c)
	}
	if e := a.expect(t, "room.removed"); e["reason"] != "kicked" {
		t.Fatalf("kick event: %v", e)
	}
	if c, _ := join(a, fee); c != http.StatusForbidden {
		t.Fatalf("kicked rejoined: %d", c)
	}
	if c := call(t, "GET", "/v1/rooms/not-a-uuid", a.token, nil, nil); c != http.StatusNotFound {
		t.Fatalf("bad id: %d", c)
	}

	// Co-hosts: only the host names them; they make speakers; the room lives
	// on while one of them is in it, and ends when the last one leaves.
	d := login(t, "male", []string{"mr"}, lat, lng)
	defer d.ws.CloseNow()
	topup(t, b, 10000)
	topup(t, d, 10000)
	if c, _ := join(b, fee); c != 200 {
		t.Fatalf("b joins: %d", c)
	}
	if c, _ := join(d, fee); c != 200 {
		t.Fatalf("d joins: %d", c)
	}
	if c := role(b, d.id, "cohost"); c != http.StatusForbidden {
		t.Fatalf("listener named a co-host: %d", c)
	}
	if c := role(host, b.id, "cohost"); c != http.StatusNoContent {
		t.Fatalf("make co-host: %d", c)
	}
	if e := b.expect(t, "room.role"); e["role"] != "cohost" {
		t.Fatalf("co-host event: %v", e)
	}
	if c := role(b, d.id, "speaker"); c != http.StatusNoContent {
		t.Fatalf("co-host makes a speaker: %d", c)
	}
	if c := role(b, d.id, "cohost"); c != http.StatusForbidden {
		t.Fatalf("co-host named a co-host: %d", c)
	}
	if c := call(t, "POST", "/v1/rooms/"+id+"/members/"+host.id+"/kick", b.token, nil, nil); c == http.StatusNoContent {
		t.Fatalf("co-host kicked the host")
	}
	if c := call(t, "POST", "/v1/rooms/"+id+"/leave", host.token, nil, nil); c != http.StatusNoContent {
		t.Fatalf("host leaves: %d", c)
	}
	got = roomResp{}
	call(t, "GET", "/v1/rooms/"+id, d.token, nil, &got.Room)
	if got.Room.Status != "live" {
		t.Fatalf("room ended with a co-host in it: %+v", got.Room)
	}
	if c := call(t, "POST", "/v1/rooms/"+id+"/leave", b.token, nil, nil); c != http.StatusNoContent {
		t.Fatalf("co-host leaves: %d", c)
	}
	if e := d.expect(t, "room.ended"); e["room_id"] != id {
		t.Fatalf("end event: %v", e)
	}
	if c, _ := join(d, fee); c != http.StatusGone {
		t.Fatalf("joined an ended room: %d", c)
	}

	// A per-minute room: joining pays the first minute.
	c, room = create(host, map[string]any{"title": "Per minute", "fee_kind": "minute", "fee": 500})
	if c != http.StatusCreated {
		t.Fatalf("create per-minute: %d", c)
	}
	id = room.Room.ID
	before := balance(t, b)
	if c, j := join(b, 500); c != 200 || j.Balance == nil || *j.Balance != before-500 {
		t.Fatalf("per-minute join: %d %+v", c, j)
	}
	// Rejoining within the paid minute costs nothing.
	call(t, "POST", "/v1/rooms/"+id+"/leave", b.token, nil, nil)
	if c, j := join(b, 500); c != 200 || j.Balance != nil {
		t.Fatalf("per-minute rejoin: %d %+v", c, j)
	}
	if c := call(t, "POST", "/v1/rooms/"+id+"/end", b.token, nil, nil); c != http.StatusForbidden {
		t.Fatalf("listener ended the room: %d", c)
	}
	if c := call(t, "POST", "/v1/rooms/"+id+"/end", host.token, nil, nil); c != http.StatusNoContent {
		t.Fatalf("end: %d", c)
	}

	// With no co-host, the host leaving ends it at once.
	c, room = create(host, map[string]any{"title": "Short one"})
	if c != http.StatusCreated {
		t.Fatalf("create: %d", c)
	}
	call(t, "POST", "/v1/rooms/"+room.Room.ID+"/leave", host.token, nil, nil)
	got = roomResp{}
	call(t, "GET", "/v1/rooms/"+room.Room.ID, host.token, nil, &got.Room)
	if got.Room.Status != "ended" {
		t.Fatalf("host left, room still %q", got.Room.Status)
	}
}

// mustRoom is the id of u's live room.
func mustRoom(t *testing.T, u *user) string {
	t.Helper()
	var list struct {
		Rooms []struct {
			ID   string `json:"id"`
			Host struct {
				ID string `json:"id"`
			} `json:"host"`
		} `json:"rooms"`
	}
	call(t, "GET", "/v1/rooms", u.token, nil, &list)
	for _, r := range list.Rooms {
		if r.Host.ID == u.id {
			return r.ID
		}
	}
	t.Fatal("no live room")
	return ""
}
