package billing

import "testing"

func cfg() Config {
	c := Config{
		Enabled: true, PayerGenders: []string{"male"}, EarnerGenders: []string{"female"},
		RatePerMinute: 500, MinBalanceMinutes: 2, RevenueShareBps: 3000,
	}
	c.Eligibility.MinTotalTalkSeconds = 36000
	c.Eligibility.MinLongCalls = 1
	return c
}

func TestEligibility(t *testing.T) {
	c := cfg()
	if c.Eligible("female", Stats{TotalSeconds: 35999, LongCallsCount: 5}) {
		t.Fatal("under 10h should not be eligible")
	}
	if c.Eligible("female", Stats{TotalSeconds: 36000, LongCallsCount: 0}) {
		t.Fatal("no long call should not be eligible")
	}
	if !c.Eligible("female", Stats{TotalSeconds: 36000, LongCallsCount: 1}) {
		t.Fatal("should be eligible")
	}
	if c.Eligible("male", Stats{TotalSeconds: 99999, LongCallsCount: 9}) {
		t.Fatal("non-earner gender should never be eligible")
	}
}

func TestSettle(t *testing.T) {
	c := cfg()
	boy := Party{UserID: "b", Gender: "male", Balance: 10_000}
	girl := Party{UserID: "g", Gender: "female", Eligible: true}

	got := c.Settle(61, boy, girl) // 2 billable minutes = 1000
	if len(got) != 2 || got[0].Amount != -1000 || got[1].UserID != "g" || got[1].Amount != 300 {
		t.Fatalf("unexpected entries %+v", got)
	}

	girl.Eligible = false
	if got := c.Settle(61, girl, boy); len(got) != 1 || got[0].UserID != "b" {
		t.Fatalf("ineligible earner should get nothing: %+v", got)
	}

	boy.Balance = 700
	if got := c.Settle(600, boy, girl); got[0].Amount != -700 {
		t.Fatalf("charge must be capped at balance: %+v", got)
	}

	c.Enabled = false
	if got := c.Settle(600, boy, girl); got != nil {
		t.Fatalf("disabled billing must not charge: %+v", got)
	}
}

func TestMaxCallSeconds(t *testing.T) {
	c := cfg()
	if _, err := c.MaxCallSeconds("male", 999); err != ErrInsufficientBalance {
		t.Fatalf("expected insufficient balance, got %v", err)
	}
	if s, _ := c.MaxCallSeconds("male", 2500); s != 300 {
		t.Fatalf("expected 300s, got %d", s)
	}
	if s, err := c.MaxCallSeconds("female", 0); s != 0 || err != nil {
		t.Fatal("non-payer is unlimited")
	}
}
