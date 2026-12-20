//go:build e2e

package e2e

import (
	"math/rand"
	"testing"
	"time"
)

type walletResp struct {
	Balance  int64 `json:"balance"`  // deposit wallet
	Earnings int64 `json:"earnings"` // earnings wallet
	Gifts    []struct {
		ID    string `json:"id"`
		Price int64  `json:"price"`
	} `json:"gifts"`
}

func balance(t *testing.T, u *user) int64 {
	t.Helper()
	var w walletResp
	if c := call(t, "GET", "/v1/wallet", u.token, nil, &w); c != 200 {
		t.Fatalf("wallet: %d", c)
	}
	return w.Balance
}

// earnings is the earnings wallet: what others paid, minus the cut.
func earnings(t *testing.T, u *user) int64 {
	t.Helper()
	var w walletResp
	if c := call(t, "GET", "/v1/wallet", u.token, nil, &w); c != 200 {
		t.Fatalf("wallet: %d", c)
	}
	return w.Earnings
}

// Add money through the dummy gateway, send a gift in a call, and check the
// receiver is credited (minus the platform cut) when the call ends.
func TestWalletAndGifts(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	boy := login(t, "male", []string{"mr"}, lat, lng)
	girl := login(t, "female", []string{"mr"}, lat, lng)
	defer boy.ws.CloseNow()
	defer girl.ws.CloseNow()

	// Top-up: order -> provider charge (credits like a webhook) -> app verify (no double credit).
	var o struct {
		OrderID string `json:"order_id"`
	}
	if c := call(t, "POST", "/v1/wallet/orders", boy.token, map[string]any{"amount": 10000}, &o); c != 201 {
		t.Fatalf("create order: %d", c)
	}
	var pay struct {
		PaymentID string `json:"payment_id"`
		Signature string `json:"signature"`
	}
	if c := call(t, "POST", "/v1/payments/dummy/charge", girl.token, map[string]any{"order_id": o.OrderID, "outcome": "success"}, nil); c != 404 {
		t.Fatalf("someone else's order charged: %d", c)
	}
	if c := call(t, "POST", "/v1/payments/dummy/charge", boy.token, map[string]any{"order_id": o.OrderID, "outcome": "success"}, &pay); c != 200 {
		t.Fatalf("charge: %d", c)
	}
	if c := call(t, "POST", "/v1/wallet/orders/"+o.OrderID+"/verify", boy.token, map[string]any{"payment_id": pay.PaymentID, "signature": "forged"}, nil); c != 400 {
		t.Fatalf("forged signature: %d", c)
	}
	if c := call(t, "POST", "/v1/wallet/orders/"+o.OrderID+"/verify", boy.token, map[string]any{"payment_id": pay.PaymentID, "signature": pay.Signature}, nil); c != 200 {
		t.Fatalf("verify: %d", c)
	}
	if b := balance(t, boy); b != 10000 {
		t.Fatalf("balance after top-up = %d, want 10000 (credited once)", b)
	}
	var o2 struct {
		OrderID string `json:"order_id"`
	}
	call(t, "POST", "/v1/wallet/orders", boy.token, map[string]any{"amount": 5000}, &o2)
	if c := call(t, "POST", "/v1/payments/dummy/charge", boy.token, map[string]any{"order_id": o2.OrderID, "outcome": "failure"}, nil); c != 402 {
		t.Fatalf("failed payment: %d", c)
	}
	if c := call(t, "POST", "/v1/wallet/orders", boy.token, map[string]any{"amount": 5}, nil); c != 400 {
		t.Fatalf("tiny top-up allowed: %d", c)
	}

	// Call.
	boy.send(t, map[string]any{"type": "match.request", "want": "female"})
	boy.expect(t, "match.searching")
	time.Sleep(100 * time.Millisecond)
	girl.send(t, map[string]any{"type": "match.request", "want": "male"})
	callID := boy.expect(t, "match.found")["call_id"].(string)
	girl.expect(t, "match.found")
	boy.send(t, map[string]any{"type": "call.connected", "call_id": callID})
	boy.expect(t, "call.started")
	girl.expect(t, "call.started")

	// Too expensive, then affordable.
	boy.send(t, map[string]any{"type": "gift.send", "call_id": callID, "gift_id": "watch"})
	if e := boy.expectAny(t); e["type"] != "gift.error" || e["code"] != "insufficient_balance" {
		t.Fatalf("want insufficient_balance, got %v", e)
	}
	boy.send(t, map[string]any{"type": "gift.send", "call_id": callID, "gift_id": "teddy"})
	sent := boy.expect(t, "gift.sent")
	if sent["balance"].(float64) != 5000 {
		t.Fatalf("sender balance after gift: %v", sent)
	}
	got := girl.expect(t, "gift.received")
	if g := got["gift"].(map[string]any); g["gift_id"] != "teddy" || g["net"].(float64) != 3500 {
		t.Fatalf("received: %v", got)
	}
	if b := earnings(t, girl); b != 0 {
		t.Fatalf("receiver credited before the call ended: %d", b)
	}

	boy.send(t, map[string]any{"type": "call.end", "call_id": callID})
	eb := boy.expect(t, "call.ended")
	eg := girl.expect(t, "call.ended")
	// The call shows the gift's full price; the wallet gets it minus the cut.
	if eg["gifts_earned"].(float64) != 5000 || eg["gifts_received"].(float64) != 1 || eb["gifts_spent"].(float64) != 5000 {
		t.Fatalf("call.ended gift totals: boy %v / girl %v", eb, eg)
	}
	if b := earnings(t, girl); b != 3500 {
		t.Fatalf("receiver earnings = %d, want 3500 (70%% of 5000)", b)
	}
	if b := balance(t, girl); b != 0 {
		t.Fatalf("receiver deposit = %d, want 0 (earnings stay apart)", b)
	}
	if b := balance(t, boy); b != 5000 {
		t.Fatalf("sender balance = %d, want 5000", b)
	}
}
