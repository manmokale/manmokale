// Package wallet holds the money users add (top-ups through a payment
// gateway) and spend on calls, gifts and paid media: the deposit wallet.
// What others pay someone lands, minus a configurable platform cut, in their
// earnings wallet, which can only be withdrawn (payout.go).
//
// Amounts are integer minor units (paise) and every movement goes through
// billing.Post, so the append-only ledger stays the source of truth.
package wallet

import (
	"fmt"
	"slices"
)

type Config struct {
	Enabled      bool    `yaml:"enabled"`
	Currency     string  `yaml:"currency"`
	TopupAmounts []int64 `yaml:"topup_amounts"` // quick picks shown in the app
	MinTopup     int64   `yaml:"min_topup"`
	MaxTopup     int64   `yaml:"max_topup"`
	Payments     struct {
		// dummy: a built-in test gateway (no real money). A real provider
		// (Razorpay, ...) implements the same Gateway interface.
		Provider    string `yaml:"provider"`
		DummySecret string `yaml:"dummy_secret"` // env PAYMENT_DUMMY_SECRET
	} `yaml:"payments"`
	Gifts   GiftConfig   `yaml:"gifts"`
	Talk    TalkConfig   `yaml:"talk"`
	Media   MediaConfig  `yaml:"media"`
	Payouts PayoutConfig `yaml:"payouts"`
}

// PayoutConfig: withdrawals from the earnings wallet to a UPI id. The money
// is held when someone asks; the transfer is made by hand and then marked
// paid (or failed, which returns it) through the admin API.
type PayoutConfig struct {
	Enabled bool `yaml:"enabled"`
	// The smallest withdrawal.
	MinAmount int64 `yaml:"min_amount"`
	// Bearer token for /v1/admin/payouts; empty turns the admin API off.
	// Env PAYOUT_ADMIN_TOKEN.
	AdminToken string `yaml:"admin_token"`
}

// MediaConfig: a photo, video or voice note sent in chat can have a price;
// the friend pays it once to open it, and the sender gets it minus the cut.
type MediaConfig struct {
	Enabled bool `yaml:"enabled"`
	// Share of each unlock the platform keeps, in basis points (3000 = 30%).
	PlatformCutBps int64 `yaml:"platform_cut_bps"`
	// The prices people can pick (free is always allowed).
	Prices []int64 `yaml:"prices"`
}

// MediaPriceAllowed reports whether price is one people can put on media (0 = free).
func (c Config) MediaPriceAllowed(price int64) bool {
	return price == 0 || (c.Enabled && c.Media.Enabled && slices.Contains(c.Media.Prices, price))
}

// TalkConfig: people set a per-minute rate for direct calls to them. The
// caller pays it as each minute starts; the callee gets it minus the cut.
type TalkConfig struct {
	Enabled bool `yaml:"enabled"`
	// Share of each minute the platform keeps, in basis points (3000 = 30%).
	PlatformCutBps int64 `yaml:"platform_cut_bps"`
	// The rates people can pick (0 = free), per minute.
	Rates []int64 `yaml:"rates"`
	// The rates people can pick for video calls (0 = free), per minute.
	VideoRates []int64 `yaml:"video_rates"`
}

// Allowed reports whether rate is one people can choose.
func (t TalkConfig) Allowed(rate int64) bool {
	return rate == 0 || (t.Enabled && slices.Contains(t.Rates, rate))
}

// AllowedVideo reports whether rate is one people can choose for video.
func (t TalkConfig) AllowedVideo(rate int64) bool {
	return rate == 0 || (t.Enabled && slices.Contains(t.VideoRates, rate))
}

type GiftConfig struct {
	Enabled bool `yaml:"enabled"`
	// Share of each gift the platform keeps, in basis points (3000 = 30%).
	PlatformCutBps int64  `yaml:"platform_cut_bps"`
	Catalog        []Gift `yaml:"catalog"`
}

// Gift is one item in the catalog. Its display name is the i18n key gift_<id>.
type Gift struct {
	ID    string `yaml:"id" json:"id"`
	Emoji string `yaml:"emoji" json:"emoji"`
	Price int64  `yaml:"price" json:"price"`
}

func (c Config) Validate() error {
	if !c.Enabled {
		return nil
	}
	if c.MinTopup <= 0 || c.MaxTopup < c.MinTopup {
		return fmt.Errorf("wallet: min_topup must be > 0 and <= max_topup")
	}
	switch c.Payments.Provider {
	case "dummy":
		if c.Payments.DummySecret == "" {
			return fmt.Errorf("wallet.payments.dummy_secret is required for the dummy gateway")
		}
	default:
		return fmt.Errorf("wallet.payments.provider %q is not supported", c.Payments.Provider)
	}
	g := c.Gifts
	if g.PlatformCutBps < 0 || g.PlatformCutBps > 10000 {
		return fmt.Errorf("wallet.gifts.platform_cut_bps must be 0..10000")
	}
	if t := c.Talk; t.PlatformCutBps < 0 || t.PlatformCutBps > 10000 {
		return fmt.Errorf("wallet.talk.platform_cut_bps must be 0..10000")
	}
	if !wholeCoins(c.Talk.Rates...) || !wholeCoins(c.Talk.VideoRates...) {
		return fmt.Errorf("wallet.talk.rates and video_rates must be whole coins (> 0, multiples of %d paise)", PaisePerCoin)
	}
	if m := c.Media; m.PlatformCutBps < 0 || m.PlatformCutBps > 10000 {
		return fmt.Errorf("wallet.media.platform_cut_bps must be 0..10000")
	}
	if !wholeCoins(c.Media.Prices...) {
		return fmt.Errorf("wallet.media.prices must be whole coins (> 0, multiples of %d paise)", PaisePerCoin)
	}
	if !wholeCoins(c.TopupAmounts...) || !wholeCoins(c.MinTopup) {
		return fmt.Errorf("wallet.topup_amounts and min_topup must be whole coins")
	}
	if p := c.Payouts; p.Enabled && p.MinAmount <= 0 {
		return fmt.Errorf("wallet.payouts.min_amount must be > 0")
	}
	seen := map[string]bool{}
	for _, it := range g.Catalog {
		if it.ID == "" || it.Emoji == "" || !wholeCoins(it.Price) || seen[it.ID] {
			return fmt.Errorf("wallet.gifts.catalog: bad or duplicate item %q", it.ID)
		}
		seen[it.ID] = true
	}
	return nil
}

func (g GiftConfig) Find(id string) (Gift, bool) {
	i := slices.IndexFunc(g.Catalog, func(x Gift) bool { return x.ID == id })
	if i < 0 {
		return Gift{}, false
	}
	return g.Catalog[i], true
}

// PaisePerCoin: the app shows coins, 2 to a rupee. Amounts stay in paise;
// every price and every earning is a whole number of coins.
const PaisePerCoin = 50

// Split returns what the receiver gets and what the platform keeps. The
// receiver's share is rounded down to whole coins; the platform keeps the rest.
func Split(price, cutBps int64) (net, cut int64) {
	net = (price - price*cutBps/10000) / PaisePerCoin * PaisePerCoin
	return net, price - net
}

// wholeCoins reports whether every amount is a positive whole number of coins.
func wholeCoins(amounts ...int64) bool {
	for _, a := range amounts {
		if a <= 0 || a%PaisePerCoin != 0 {
			return false
		}
	}
	return true
}
