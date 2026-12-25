package main

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"strconv"
	"sync"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pavanyewale/manmokale/backend/internal/appcfg"
	"github.com/pavanyewale/manmokale/backend/internal/billing"
	"github.com/pavanyewale/manmokale/backend/internal/config"
	"github.com/pavanyewale/manmokale/backend/internal/i18n"
	"github.com/pavanyewale/manmokale/backend/internal/live"
	"github.com/pavanyewale/manmokale/backend/internal/matching"
	"github.com/pavanyewale/manmokale/backend/internal/rooms"
	"github.com/pavanyewale/manmokale/backend/internal/settings"
	"github.com/pavanyewale/manmokale/backend/internal/terms"
	"github.com/pavanyewale/manmokale/backend/internal/themes"
	"github.com/pavanyewale/manmokale/backend/internal/topics"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
)

// liveSettings are the settings admins edit from the admin app: sections of
// config.yaml (credentials and infrastructure stay in the file and env),
// the languages and strings, and the terms. The services read them live.
type liveSettings struct {
	users    *live.Value[appcfg.Users]
	uploads  *live.Value[appcfg.Uploads]
	otp      *live.Value[config.OTPConfig]
	longCall *live.Value[int]
	billing  *live.Value[billing.Config]
	wallet   *live.Value[wallet.Config]
	matching *live.Value[matching.Config]
	rooms    *live.Value[rooms.Config]
	topics   *live.Value[topics.Config]
	themes   *live.Value[themes.Config]
	langs    *live.Value[[]i18n.Language]
	terms    *terms.Live
	catalog  *i18n.Catalog

	store   *settings.Store
	strings *settings.Strings
	strFile *i18n.File

	termsMu  sync.Mutex
	termsRaw []byte

	// Set once the services that hold their own copy exist.
	onMatching func(matching.Config)
	onOTP      func(config.OTPConfig)
}

// callsSettings is the admin-edited part of calls (ICE servers carry TURN
// credentials and stay in the file and env).
type callsSettings struct {
	LongCallSeconds int `yaml:"long_call_seconds"`
}

// section builds a settings section for a value of type T: the stored text
// is read over base (the file's values, env applied), so fields it leaves
// out keep the file's; check fixes up and validates; set puts it live.
func section[T any](key, title, about string, def []byte, base T, check func(*T) error, set func(T)) *settings.Section {
	return &settings.Section{
		Key: key, Title: title, About: about, Default: def,
		Check: func(text []byte) (func(), error) {
			v := base
			if err := settings.Decode(text, &v); err != nil {
				return nil, err
			}
			if check != nil {
				if err := check(&v); err != nil {
					return nil, err
				}
			}
			return func() { set(v) }, nil
		},
	}
}

func newLiveSettings(cfgPath string, cfg *config.Config, pool *pgxpool.Pool) (*liveSettings, error) {
	file, err := os.ReadFile(cfgPath)
	if err != nil {
		return nil, err
	}
	stringsYAML, err := os.ReadFile(cfg.I18n.StringsFile)
	if err != nil {
		return nil, err
	}
	strFile, err := i18n.ReadFile(cfg.I18n.StringsFile)
	if err != nil {
		return nil, err
	}
	termsYAML, err := os.ReadFile(cfg.Terms.File)
	if err != nil {
		return nil, err
	}
	catalog, err := i18n.New(cfg.I18n.DefaultLanguage, strFile.Languages, strFile.Strings)
	if err != nil {
		return nil, err
	}

	ls := &liveSettings{
		users:    live.New(cfg.Users),
		uploads:  live.New(appcfg.Uploads{MaxAvatarBytes: cfg.Storage.MaxAvatarBytes, MaxMediaBytes: cfg.Storage.MaxMediaBytes}),
		otp:      live.New(cfg.Auth.OTP),
		longCall: live.New(cfg.Calls.LongCallSeconds),
		billing:  live.New(cfg.Billing),
		wallet:   live.New(cfg.Wallet),
		matching: live.New(matching.Normalize(cfg.Matching)),
		rooms:    live.New(cfg.Rooms),
		topics:   live.New(cfg.Topics),
		themes:   live.New(cfg.Themes),
		langs:    live.New(strFile.Languages),
		terms:    &terms.Live{},
		catalog:  catalog,
		store:    &settings.Store{Pool: pool},
		strFile:  strFile,
	}
	ls.strings = &settings.Strings{Pool: pool, Catalog: catalog, Languages: func() []i18n.Language { return *ls.langs.Get() }}
	t, err := ls.renderTerms(termsYAML)
	if err != nil {
		return nil, fmt.Errorf("terms: %w", err)
	}
	ls.termsRaw = termsYAML
	ls.terms.Set(t)

	// The file's text for each section, comments kept.
	from := func(src []byte, path []string, drop, only []string) []byte {
		if err != nil {
			return nil
		}
		var b []byte
		if b, err = settings.Extract(src, path, drop, only); err != nil {
			err = fmt.Errorf("%v: %w", path, err)
		}
		return b
	}
	envLocked := func(env string) bool { return os.Getenv(env) != "" }
	lock := func(s *settings.Section, env, field string) *settings.Section {
		if envLocked(env) {
			s.Locked = append(s.Locked, field+" (set by "+env+")")
		}
		return s
	}

	st := ls.store
	st.Add(section("users", "Users", "Minimum age, location precision, People page size and Recently joined.",
		from(file, []string{"users"}, nil, nil), cfg.Users,
		func(v *appcfg.Users) error { v.Normalize(); return nil },
		func(v appcfg.Users) { ls.users.Set(v); ls.rerenderTerms() }))

	st.Add(section("uploads", "Upload limits", "Largest photo and video people can upload, in bytes.",
		from(file, []string{"storage"}, nil, []string{"max_avatar_bytes", "max_media_bytes"}),
		appcfg.Uploads{MaxAvatarBytes: cfg.Storage.MaxAvatarBytes, MaxMediaBytes: cfg.Storage.MaxMediaBytes},
		func(v *appcfg.Uploads) error { v.Normalize(); return nil },
		ls.uploads.Set))

	otp := section("otp", "Login codes (OTP)", "Code length, how long a code lasts, the wait before a new one and the tries allowed.",
		from(file, []string{"auth", "otp"}, []string{"dev_mode"}, nil), cfg.Auth.OTP,
		func(v *config.OTPConfig) error {
			v.DevMode = cfg.Auth.OTP.DevMode // never admin-edited
			if v.Length < 4 || v.Length > 10 || v.TTL <= 0 || v.Cooldown < 0 || v.MaxAttempts <= 0 {
				return fmt.Errorf("length must be 4..10, ttl > 0, cooldown >= 0 and max_attempts > 0")
			}
			return nil
		},
		func(v config.OTPConfig) {
			ls.otp.Set(v)
			if ls.onOTP != nil {
				ls.onOTP(v)
			}
		})
	otp.Note = "The app's texts mention a 6-digit code and a 30-second wait: change them in Strings too."
	st.Add(otp)

	st.Add(section("calls", "Calls", "How long a call must last to count as a long conversation.",
		from(file, []string{"calls"}, []string{"ice_servers"}, nil),
		callsSettings{LongCallSeconds: cfg.Calls.LongCallSeconds},
		func(v *callsSettings) error {
			if v.LongCallSeconds <= 0 {
				return fmt.Errorf("long_call_seconds must be > 0")
			}
			return nil
		},
		func(v callsSettings) {
			ls.longCall.Set(v.LongCallSeconds)
			b := *ls.billing.Get()
			b.LongCallSeconds = v.LongCallSeconds
			ls.billing.Set(b)
		}))

	st.Add(lock(section("billing", "Per-minute billing", "Charging by gender per minute (off) and earner eligibility.",
		from(file, []string{"billing"}, nil, nil), cfg.Billing,
		func(v *billing.Config) error {
			if envLocked("BILLING_ENABLED") {
				v.Enabled = cfg.Billing.Enabled
			}
			v.LongCallSeconds = *ls.longCall.Get()
			return v.Validate()
		},
		ls.billing.Set), "BILLING_ENABLED", "enabled"))

	walletSec := lock(section("wallet", "Wallet and prices", "Top-ups, gifts, paid talk rates, paid media prices, withdrawals and the platform cuts.",
		from(file, []string{"wallet"}, []string{"payments", "payouts.admin_token"}, nil), cfg.Wallet,
		func(v *wallet.Config) error {
			// The gateway and the admin token stay in the file and env.
			v.Payments = cfg.Wallet.Payments
			v.Payouts.AdminToken = cfg.Wallet.Payouts.AdminToken
			if envLocked("WALLET_ENABLED") {
				v.Enabled = cfg.Wallet.Enabled
			}
			return v.Validate()
		},
		func(v wallet.Config) { ls.wallet.Set(v); ls.rerenderTerms() }), "WALLET_ENABLED", "enabled")
	walletSec.Note = "The payment gateway is set in the server's config, not here. The cuts also appear in the terms."
	st.Add(walletSec)

	matchSec := section("matching", "Find someone", "How long a search waits, the search radius steps and how recent partners are held back.",
		from(file, []string{"matching"}, nil, nil), cfg.Matching,
		func(v *matching.Config) error {
			*v = matching.Normalize(*v)
			if v.MaxWait < 0 || v.RecentPeerWindow < 0 || v.RecentPeerGrace < 0 {
				return fmt.Errorf("max_wait, recent_peer_window and recent_peer_grace can't be negative")
			}
			return nil
		},
		func(v matching.Config) {
			ls.matching.Set(v)
			if ls.onMatching != nil {
				ls.onMatching(v)
			}
		})
	matchSec.Note = "tick_interval applies after the next restart."
	st.Add(matchSec)

	roomSec := lock(section("rooms", "Rooms", "Live rooms on or off, speakers and members per room, how long a host may drop.",
		from(file, []string{"rooms"}, nil, nil), cfg.Rooms,
		func(v *rooms.Config) error {
			if envLocked("ROOMS_ENABLED") {
				v.Enabled = cfg.Rooms.Enabled
			}
			v.Normalize()
			return nil
		},
		ls.rooms.Set), "ROOMS_ENABLED", "enabled")
	roomSec.Note = "tick applies after the next restart. Rooms also need LiveKit, set in the server's config."
	st.Add(roomSec)

	st.Add(section("topics", "Topics", "What people can pick to talk about, and how many. A topic's name is the string topic_<id>.",
		from(file, []string{"topics"}, nil, nil), cfg.Topics,
		func(v *topics.Config) error { return v.Validate() },
		ls.topics.Set))

	st.Add(section("themes", "Festive themes", "Greeting, colours and snow shown between two dates. The greeting is a string key.",
		from(file, []string{"themes"}, nil, nil), cfg.Themes,
		func(v *themes.Config) error { return v.Validate() },
		ls.themes.Set))

	langSec := section("languages", "Languages", "Languages the app can be shown in (ui) and people can talk in (talk).",
		from(stringsYAML, []string{"languages"}, nil, nil), strFile.Languages,
		func(v *[]i18n.Language) error {
			seen := map[string]bool{}
			def := false
			for _, l := range *v {
				if l.Code == "" || l.Name == "" || seen[l.Code] {
					return fmt.Errorf("every language needs a code and a name, and codes must be unique")
				}
				seen[l.Code] = true
				if l.Code == cfg.I18n.DefaultLanguage && l.UI {
					def = true
				}
			}
			if !def {
				return fmt.Errorf("%q must be listed with ui: true", cfg.I18n.DefaultLanguage)
			}
			return nil
		},
		func(v []i18n.Language) { ls.langs.Set(v); ls.strings.Rebuild() })
	langSec.Note = "A UI language needs its strings: add them in Strings."
	st.Add(langSec)

	termsSec := &settings.Section{
		Key: "terms", Title: "Terms and conditions",
		About:   "The terms shown before login. Raise version when the change matters: everyone accepts again.",
		Note:    "{app}, {min_age}, {talk_cut}, {talk_keep}, {gift_cut} and {gift_keep} are filled in from the settings.",
		Default: termsYAML,
		Check: func(text []byte) (func(), error) {
			t, err := ls.renderTerms(text)
			if err != nil {
				return nil, err
			}
			raw := append([]byte(nil), text...)
			return func() {
				ls.termsMu.Lock()
				ls.termsRaw = raw
				ls.termsMu.Unlock()
				ls.terms.Set(t)
			}, nil
		},
	}
	st.Add(termsSec)
	if err != nil {
		return nil, err
	}
	return ls, nil
}

// load seeds the database from the files and puts what is stored live.
func (ls *liveSettings) load(ctx context.Context) error {
	if err := ls.store.Load(ctx); err != nil {
		return err
	}
	return ls.strings.Load(ctx, ls.strFile.Strings)
}

// renderTerms fills the terms' placeholders from the current settings.
func (ls *liveSettings) renderTerms(raw []byte) (*terms.Terms, error) {
	pct := func(bps int64) string { return strconv.FormatInt(bps/100, 10) }
	w := ls.wallet.Get()
	return terms.Parse(raw, map[string]string{
		"app":       "Preetoo",
		"min_age":   strconv.Itoa(ls.users.Get().MinAge),
		"talk_cut":  pct(w.Talk.PlatformCutBps),
		"talk_keep": pct(10000 - w.Talk.PlatformCutBps),
		"gift_cut":  pct(w.Gifts.PlatformCutBps),
		"gift_keep": pct(10000 - w.Gifts.PlatformCutBps),
	})
}

// rerenderTerms refills the terms after a setting they mention changed.
func (ls *liveSettings) rerenderTerms() {
	ls.termsMu.Lock()
	raw := ls.termsRaw
	ls.termsMu.Unlock()
	if raw == nil {
		return
	}
	t, err := ls.renderTerms(raw)
	if err != nil {
		slog.Error("terms", "err", err)
		return
	}
	ls.terms.Set(t)
}
