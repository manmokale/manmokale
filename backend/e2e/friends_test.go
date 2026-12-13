//go:build e2e

package e2e

import (
	"math/rand"
	"testing"
	"time"
)

// Two people become friends during a call (both agree), chat, and a block ends it.
func TestFriendsAndChat(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	boy := login(t, "male", []string{"mr"}, lat, lng)
	girl := login(t, "female", []string{"mr"}, lat, lng)
	other := login(t, "male", []string{"hi"}, lat+5, lng)
	defer boy.ws.CloseNow()
	defer girl.ws.CloseNow()
	defer other.ws.CloseNow()

	// Not in a call: refused.
	boy.send(t, map[string]any{"type": "friend.request", "call_id": "00000000-0000-0000-0000-000000000000"})
	if e := boy.expect(t, "friend.error"); e["code"] != "not_in_call" {
		t.Fatalf("want not_in_call, got %v", e)
	}

	boy.send(t, map[string]any{"type": "match.request", "want": "female"})
	boy.expect(t, "match.searching")
	time.Sleep(100 * time.Millisecond)
	girl.send(t, map[string]any{"type": "match.request", "want": "male"})
	callID := boy.expect(t, "match.found")["call_id"].(string)
	girl.expect(t, "match.found")
	boy.send(t, map[string]any{"type": "call.connected", "call_id": callID})
	boy.expect(t, "call.started")
	girl.expect(t, "call.started")

	boy.send(t, map[string]any{"type": "friend.request", "call_id": callID})
	if s := boy.expect(t, "friend.status"); s["status"] != "outgoing" {
		t.Fatalf("after asking: %v", s)
	}
	if r := girl.expect(t, "friend.request"); r["from"].(map[string]any)["id"] != boy.id {
		t.Fatalf("request: %v", r)
	}
	// Not friends yet: no chat.
	if c := call(t, "POST", "/v1/chats/"+girl.id+"/messages", boy.token, map[string]any{"body": "hi"}, nil); c != 403 {
		t.Fatalf("chat before accept: %d", c)
	}
	girl.send(t, map[string]any{"type": "friend.request", "call_id": callID}) // accepting = asking back
	if s := girl.expect(t, "friend.status"); s["status"] != "friends" {
		t.Fatalf("after accepting: %v", s)
	}
	if a := boy.expect(t, "friend.accepted"); a["friend"].(map[string]any)["id"] != girl.id {
		t.Fatalf("accepted: %v", a)
	}
	boy.send(t, map[string]any{"type": "call.end", "call_id": callID})
	boy.expect(t, "call.ended")

	// Chat.
	var m map[string]any
	if c := call(t, "POST", "/v1/chats/"+boy.id+"/messages", girl.token, map[string]any{"body": "  hello Ravi  "}, &m); c != 201 || m["body"] != "hello Ravi" {
		t.Fatalf("send: %d %v", c, m)
	}
	if got := boy.expect(t, "chat.message"); got["message"].(map[string]any)["body"] != "hello Ravi" {
		t.Fatalf("delivered: %v", got)
	}
	var l struct {
		Friends []struct {
			ID     string `json:"id"`
			Unread int    `json:"unread"`
			Online bool   `json:"online"`
		} `json:"friends"`
	}
	call(t, "GET", "/v1/friends", boy.token, nil, &l)
	if len(l.Friends) != 1 || l.Friends[0].ID != girl.id || l.Friends[0].Unread != 1 || !l.Friends[0].Online {
		t.Fatalf("friends list: %+v", l)
	}
	if c := call(t, "POST", "/v1/chats/"+girl.id+"/read", boy.token, nil, nil); c != 204 {
		t.Fatalf("read: %d", c)
	}
	girl.expect(t, "chat.read")
	call(t, "GET", "/v1/friends", boy.token, nil, &l)
	if l.Friends[0].Unread != 0 {
		t.Fatalf("still unread: %+v", l)
	}
	var ms struct {
		Messages []map[string]any `json:"messages"`
	}
	call(t, "GET", "/v1/chats/"+girl.id+"/messages", boy.token, nil, &ms)
	if len(ms.Messages) != 1 {
		t.Fatalf("history: %v", ms)
	}
	// Strangers can't chat.
	if c := call(t, "POST", "/v1/chats/"+girl.id+"/messages", other.token, map[string]any{"body": "hey"}, nil); c != 403 {
		t.Fatalf("stranger chat: %d", c)
	}
	if c := call(t, "GET", "/v1/chats/"+girl.id+"/messages", other.token, nil, nil); c != 403 {
		t.Fatalf("stranger read: %d", c)
	}

	// A block ends the friendship and the chat.
	if c := call(t, "POST", "/v1/users/"+boy.id+"/block", girl.token, nil, nil); c != 204 {
		t.Fatalf("block: %d", c)
	}
	call(t, "GET", "/v1/friends", boy.token, nil, &l)
	if len(l.Friends) != 0 {
		t.Fatalf("still friends after block: %+v", l)
	}
	if c := call(t, "POST", "/v1/chats/"+girl.id+"/messages", boy.token, map[string]any{"body": "?"}, nil); c != 403 {
		t.Fatalf("chat after block: %d", c)
	}
}
