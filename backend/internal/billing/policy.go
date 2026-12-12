// Package billing holds the money rules: who pays per minute, who earns a
// share, and when an earner becomes eligible. Talk stats and eligibility are
// tracked from day one; charges and earnings are only written when
// Config.Enabled is true, so turning monetization on is a config change.
package billing

import (
	"errors"
	"fmt"
	"slices"
)

var ErrInsufficientBalance = errors.New("insufficient_balance")

type Config struct {
	Enabled           bool     `yaml:"enabled"`
	Currency          string   `yaml:"currency"`
	PayerGenders      []string `yaml:"payer_genders"`
	EarnerGenders     []string `yaml:"earner_genders"`
	RatePerMinute     int64    `yaml:"rate_per_minute"`
	MinBalanceMinutes int64    `yaml:"min_balance_minutes"`
	RevenueShareBps   int64    `yaml:"revenue_share_bps"`
	Eligibility       struct {
		MinTotalTalkSeconds int64 `yaml:"min_total_talk_seconds"`
		MinLongCalls        int   `yaml:"min_long_calls"`
	} `yaml:"eligibility"`

	// Copied from calls.long_call_seconds.
	LongCallSeconds int `yaml:"-"`
}

func (c Config) Validate() error {
	if c.RevenueShareBps < 0 || c.RevenueShareBps > 10000 {
		return fmt.Errorf("billing.revenue_share_bps must be 0..10000")
	}
	if c.Enabled && c.RatePerMinute <= 0 {
		return fmt.Errorf("billing.rate_per_minute must be > 0 when billing is enabled")
	}
	return nil
}

func (c Config) IsPayer(gender string) bool  { return slices.Contains(c.PayerGenders, gender) }
func (c Config) IsEarner(gender string) bool { return slices.Contains(c.EarnerGenders, gender) }

// Stats is a user's running talk totals.
type Stats struct {
	TotalSeconds   int64
	LongCallsCount int
}

// Eligible reports whether an earner-gender user has crossed the thresholds
// (e.g. 10 h of total talk and at least one 10-minute call).
func (c Config) Eligible(gender string, s Stats) bool {
	return c.IsEarner(gender) &&
		s.TotalSeconds >= c.Eligibility.MinTotalTalkSeconds &&
		s.LongCallsCount >= c.Eligibility.MinLongCalls
}

type Party struct {
	UserID string
	Gender string
	// Only read for earners: whether they are eligible to earn (after this call's stats are added).
	Eligible bool
	// Only read for payers: current wallet balance.
	Balance int64
}

type Entry struct {
	UserID string
	Kind   string // call_charge | call_earning
	Amount int64  // negative for debits
}

// BillableMinutes rounds up: a 61-second call is 2 minutes.
func BillableMinutes(durationSeconds int64) int64 {
	if durationSeconds <= 0 {
		return 0
	}
	return (durationSeconds + 59) / 60
}

// Settle computes the ledger entries for one finished call. Each payer is
// charged per started minute (never more than their balance). If the other
// side is an eligible earner, they receive RevenueShareBps of that charge.
func (c Config) Settle(durationSeconds int64, a, b Party) []Entry {
	if !c.Enabled {
		return nil
	}
	var out []Entry
	for _, pair := range [][2]Party{{a, b}, {b, a}} {
		payer, peer := pair[0], pair[1]
		if !c.IsPayer(payer.Gender) {
			continue
		}
		charge := min(BillableMinutes(durationSeconds)*c.RatePerMinute, max(payer.Balance, 0))
		if charge <= 0 {
			continue
		}
		out = append(out, Entry{UserID: payer.UserID, Kind: "call_charge", Amount: -charge})
		if c.IsEarner(peer.Gender) && peer.Eligible {
			if earn := charge * c.RevenueShareBps / 10000; earn > 0 {
				out = append(out, Entry{UserID: peer.UserID, Kind: "call_earning", Amount: earn})
			}
		}
	}
	return out
}

// MaxCallSeconds is how long a payer can talk on their balance. 0 = unlimited.
func (c Config) MaxCallSeconds(gender string, balance int64) (int64, error) {
	if !c.Enabled || !c.IsPayer(gender) {
		return 0, nil
	}
	if balance < c.RatePerMinute*max(c.MinBalanceMinutes, 1) {
		return 0, ErrInsufficientBalance
	}
	return balance / c.RatePerMinute * 60, nil
}
