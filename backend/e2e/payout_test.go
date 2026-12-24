//go:build e2e

package e2e

import (
	"math/rand"
	"net/http"
	"os"
	"strconv"
	"testing"
)

// Earnings land in their own wallet, can't be spent, and can be withdrawn:
// held at once, cancelled or failed back, or marked paid by the admin.
// The admin half needs PAYOUT_ADMIN_TOKEN, the server's token (make e2e sets it).
func TestPayouts(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	boy := login(t, "male", []string{"mr"}, lat, lng)
	girl := login(t, "female", []string{"mr"}, lat, lng)
	defer boy.ws.CloseNow()
	defer girl.ws.CloseNow()
	befriend(t, boy, girl)

	// A 1,000-coin (₹500) chat gift: she earns 700 coins (₹350, 70%) into her earnings wallet.
	topup(t, boy, 50000)
	if c := call(t, "POST", "/v1/chats/"+girl.id+"/gifts", boy.token, map[string]any{"gift_id": "watch"}, nil); c != http.StatusCreated {
		t.Fatalf("gift: %d", c)
	}
	const earned = 35000
	if e, d := earnings(t, girl), balance(t, girl); e != earned || d != 0 {
		t.Fatalf("girl earnings %d deposit %d, want %d and 0", e, d, earned)
	}
	if e := earnings(t, boy); e != 0 {
		t.Fatalf("top-up went to earnings: %d", e)
	}

	// Earnings can't be spent.
	if c := call(t, "POST", "/v1/chats/"+boy.id+"/gifts", girl.token, map[string]any{"gift_id": "rose"}, nil); c != http.StatusPaymentRequired {
		t.Fatalf("gift paid from earnings: %d", c)
	}

	type payoutResp struct {
		Payout struct {
			ID     int64  `json:"id"`
			Status string `json:"status"`
		} `json:"payout"`
		Earnings int64 `json:"earnings"`
	}
	withdraw := func(amount int64, upi string) (int, payoutResp) {
		var out payoutResp
		c := call(t, "POST", "/v1/wallet/payouts", girl.token, map[string]any{"amount": amount, "upi_id": upi}, &out)
		return c, out
	}
	if c, _ := withdraw(20000, "not a upi"); c != http.StatusBadRequest {
		t.Fatalf("bad UPI id: %d", c)
	}
	if c, _ := withdraw(5000, "girl@okbank"); c != http.StatusBadRequest {
		t.Fatalf("below the minimum: %d", c)
	}
	if c, _ := withdraw(20025, "girl@okbank"); c != http.StatusBadRequest {
		t.Fatalf("part of a coin: %d", c)
	}
	if c, _ := withdraw(40000, "girl@okbank"); c != http.StatusPaymentRequired {
		t.Fatalf("more than earned: %d", c)
	}
	if c := call(t, "POST", "/v1/wallet/payouts", boy.token, map[string]any{"amount": 10000, "upi_id": "boy@okbank"}, nil); c != http.StatusPaymentRequired {
		t.Fatalf("deposit withdrawn: %d", c)
	}

	// Held at once.
	c, first := withdraw(20000, "girl@okbank")
	if c != http.StatusCreated || first.Payout.Status != "requested" || first.Earnings != earned-20000 {
		t.Fatalf("withdraw: %d %+v", c, first)
	}
	// Cancelled: back in the wallet; only once.
	_, second := withdraw(10000, "girl@okbank")
	if earnings(t, girl) != earned-30000 {
		t.Fatalf("second withdrawal not held")
	}
	cancel := func(u *user, id int64) int {
		return call(t, "POST", "/v1/wallet/payouts/"+strconv.FormatInt(id, 10)+"/cancel", u.token, nil, nil)
	}
	if c := cancel(boy, second.Payout.ID); c != http.StatusNotFound {
		t.Fatalf("someone else cancelled it: %d", c)
	}
	if c := cancel(girl, second.Payout.ID); c != http.StatusOK {
		t.Fatalf("cancel: %d", c)
	}
	if c := cancel(girl, second.Payout.ID); c != http.StatusConflict {
		t.Fatalf("cancelled twice: %d", c)
	}
	if e := earnings(t, girl); e != earned-20000 {
		t.Fatalf("earnings after cancel %d, want %d", e, earned-20000)
	}

	// The admin API: hidden without the token.
	if c := call(t, "GET", "/v1/admin/payouts", girl.token, nil, nil); c != http.StatusNotFound {
		t.Fatalf("admin list with a user token: %d", c)
	}
	admin := os.Getenv("PAYOUT_ADMIN_TOKEN")
	if admin == "" {
		t.Log("PAYOUT_ADMIN_TOKEN not set: admin steps skipped")
		return
	}
	var queue struct {
		Payouts []struct {
			ID     int64  `json:"id"`
			UserID string `json:"user_id"`
			UPI    string `json:"upi_id"`
		} `json:"payouts"`
	}
	if c := call(t, "GET", "/v1/admin/payouts", admin, nil, &queue); c != http.StatusOK {
		t.Fatalf("admin list: %d", c)
	}
	listed := false
	for _, p := range queue.Payouts {
		if p.ID == first.Payout.ID && p.UserID == girl.id && p.UPI == "girl@okbank" {
			listed = true
		}
		if p.ID == second.Payout.ID {
			t.Fatalf("cancelled withdrawal still in the queue")
		}
	}
	if !listed {
		t.Fatalf("withdrawal %d not in the queue", first.Payout.ID)
	}
	set := func(id int64, body map[string]any) int {
		return call(t, "POST", "/v1/admin/payouts/"+strconv.FormatInt(id, 10), admin, body, nil)
	}
	if c := set(first.Payout.ID, map[string]any{"status": "paid"}); c != http.StatusBadRequest {
		t.Fatalf("paid without a reference: %d", c)
	}
	if c := set(first.Payout.ID, map[string]any{"status": "paid", "reference": "UTR123"}); c != http.StatusOK {
		t.Fatalf("mark paid: %d", c)
	}
	if c := set(first.Payout.ID, map[string]any{"status": "failed"}); c != http.StatusConflict {
		t.Fatalf("paid then failed: %d", c)
	}
	if c := cancel(girl, first.Payout.ID); c != http.StatusConflict {
		t.Fatalf("cancelled after paid: %d", c)
	}
	// Failed: the money comes back.
	_, third := withdraw(10000, "girl@okbank")
	if c := set(third.Payout.ID, map[string]any{"status": "failed", "note": "UPI id closed"}); c != http.StatusOK {
		t.Fatalf("mark failed: %d", c)
	}
	if e := earnings(t, girl); e != earned-20000 {
		t.Fatalf("earnings after failed payout %d, want %d", e, earned-20000)
	}

	// The app's view.
	var w struct {
		Payouts struct {
			List []struct {
				ID        int64  `json:"id"`
				Status    string `json:"status"`
				Reference string `json:"reference"`
			} `json:"list"`
		} `json:"payouts"`
	}
	call(t, "GET", "/v1/wallet", girl.token, nil, &w)
	want := map[int64]string{first.Payout.ID: "paid", second.Payout.ID: "cancelled", third.Payout.ID: "failed"}
	for _, p := range w.Payouts.List {
		if want[p.ID] != "" && want[p.ID] != p.Status {
			t.Fatalf("payout %d is %s, want %s", p.ID, p.Status, want[p.ID])
		}
		delete(want, p.ID)
	}
	if len(want) != 0 {
		t.Fatalf("missing from the app's list: %v", want)
	}
}
