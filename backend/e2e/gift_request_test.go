//go:build e2e

package e2e

import (
	"fmt"
	"math/rand"
	"net/http"
	"testing"
)

type giftReq struct {
	ID          int64 `json:"id"`
	GiftRequest struct {
		GiftID string `json:"gift_id"`
		Price  int64  `json:"price"`
		Status string `json:"status"`
		Paid   int64  `json:"paid"`
		Net    int64  `json:"net"`
	} `json:"gift_request"`
}

// A friend asks for a gift in chat; the other sends it (pays, the asker
// earns it like any chat gift) or declines; the asker can cancel. Each
// request is answered once, and only by the right person.
func TestGiftRequests(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	boy := login(t, "male", []string{"mr"}, lat, lng)
	girl := login(t, "female", []string{"mr"}, lat, lng)
	defer boy.ws.CloseNow()
	defer girl.ws.CloseNow()

	ask := func(u *user, to *user, gift string) (giftReq, int) {
		var m giftReq
		c := call(t, "POST", "/v1/chats/"+to.id+"/gift-requests", u.token, map[string]any{"gift_id": gift}, &m)
		return m, c
	}
	answer := func(u *user, other *user, id int64, action string) int {
		return call(t, "POST", fmt.Sprintf("/v1/chats/%s/gift-requests/%d/%s", other.id, id, action), u.token, nil, nil)
	}

	// Only friends can ask.
	if _, c := ask(girl, boy, "rose"); c != http.StatusForbidden {
		t.Fatalf("request to a stranger: %d", c)
	}
	befriend(t, boy, girl)
	if _, c := ask(girl, boy, "nope"); c != http.StatusBadRequest {
		t.Fatalf("unknown gift: %d", c)
	}

	// She asks for a rose (₹10); he sees it arrive.
	req, c := ask(girl, boy, "rose")
	if c != http.StatusCreated || req.GiftRequest.Status != "pending" || req.GiftRequest.Price != 1000 {
		t.Fatalf("ask: %d %+v", c, req)
	}
	if e := boy.expect(t, "chat.message"); e["message"].(map[string]any)["gift_request"] == nil {
		t.Fatalf("boy got no request: %v", e)
	}

	// She can't send her own request; he can't pay without money.
	if c := answer(girl, boy, req.ID, "send"); c != http.StatusNotFound {
		t.Fatalf("asker sent her own request: %d", c)
	}
	if c := answer(boy, girl, req.ID, "send"); c != http.StatusPaymentRequired {
		t.Fatalf("send without money: %d", c)
	}

	// He tops up and sends it: charged ₹10, she earns ₹7 (70%), she's told.
	topup(t, boy, 10000)
	var sent struct {
		Message giftReq `json:"message"`
		Balance int64   `json:"balance"`
	}
	if c := call(t, "POST", fmt.Sprintf("/v1/chats/%s/gift-requests/%d/send", girl.id, req.ID), boy.token, nil, &sent); c != http.StatusOK {
		t.Fatalf("send: %d", c)
	}
	if sent.Message.GiftRequest.Status != "sent" || sent.Balance != 9000 || sent.Message.GiftRequest.Net != 700 {
		t.Fatalf("after send: %+v", sent)
	}
	if b := balance(t, boy); b != 9000 {
		t.Fatalf("boy balance %d, want 9000", b)
	}
	if e := earnings(t, girl); e != 700 {
		t.Fatalf("girl earnings %d, want 700", e)
	}
	if e := girl.expect(t, "chat.updated"); e["message"].(map[string]any)["gift_request"].(map[string]any)["status"] != "sent" {
		t.Fatalf("girl not told it was sent: %v", e)
	}

	// Paid once: a second send, a decline or a cancel are refused, nothing charged.
	for _, a := range []struct {
		u, other *user
		action   string
	}{{boy, girl, "send"}, {boy, girl, "decline"}, {girl, boy, "cancel"}} {
		if c := answer(a.u, a.other, req.ID, a.action); c != http.StatusConflict {
			t.Fatalf("%s after sent: %d", a.action, c)
		}
	}
	if b := balance(t, boy); b != 9000 {
		t.Fatalf("charged twice: balance %d", b)
	}

	// Decline and cancel, each only by the right person.
	r2, _ := ask(girl, boy, "teddy")
	if c := answer(girl, boy, r2.ID, "decline"); c != http.StatusNotFound {
		t.Fatalf("asker declined her own request: %d", c)
	}
	if c := answer(boy, girl, r2.ID, "decline"); c != http.StatusOK {
		t.Fatalf("decline: %d", c)
	}
	r3, _ := ask(girl, boy, "teddy")
	if c := answer(boy, girl, r3.ID, "cancel"); c != http.StatusNotFound {
		t.Fatalf("he cancelled her request: %d", c)
	}
	if c := answer(girl, boy, r3.ID, "cancel"); c != http.StatusOK {
		t.Fatalf("cancel: %d", c)
	}
	if c := answer(boy, girl, r3.ID, "send"); c != http.StatusConflict {
		t.Fatalf("sent a cancelled request: %d", c)
	}

	// At most 3 open requests at a time.
	for i := 0; i < 3; i++ {
		if _, c := ask(girl, boy, "rose"); c != http.StatusCreated {
			t.Fatalf("open request %d: %d", i+1, c)
		}
	}
	if _, c := ask(girl, boy, "rose"); c != http.StatusTooManyRequests {
		t.Fatalf("4th open request: %d", c)
	}

	// The chat history carries the requests and their states.
	var hist struct {
		Messages []giftReq `json:"messages"`
	}
	call(t, "GET", "/v1/chats/"+boy.id+"/messages", girl.token, nil, &hist)
	states := map[string]int{}
	for _, m := range hist.Messages {
		if m.GiftRequest.Status != "" {
			states[m.GiftRequest.Status]++
		}
	}
	if states["sent"] != 1 || states["declined"] != 1 || states["cancelled"] != 1 || states["pending"] != 3 {
		t.Fatalf("history states: %v", states)
	}
}
