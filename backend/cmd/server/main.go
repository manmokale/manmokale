// Command server runs the Manmokale monolith: REST API + WebSocket + matching.
package main

import (
	"context"
	"errors"
	"flag"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"

	"github.com/pavanyewale/manmokale/backend/internal/admin"
	"github.com/pavanyewale/manmokale/backend/internal/auth"
	"github.com/pavanyewale/manmokale/backend/internal/billing"
	"github.com/pavanyewale/manmokale/backend/internal/call"
	"github.com/pavanyewale/manmokale/backend/internal/config"
	"github.com/pavanyewale/manmokale/backend/internal/db"
	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/i18n"
	"github.com/pavanyewale/manmokale/backend/internal/matching"
	"github.com/pavanyewale/manmokale/backend/internal/places"
	"github.com/pavanyewale/manmokale/backend/internal/rooms"
	"github.com/pavanyewale/manmokale/backend/internal/safety"
	"github.com/pavanyewale/manmokale/backend/internal/social"
	"github.com/pavanyewale/manmokale/backend/internal/storage"
	"github.com/pavanyewale/manmokale/backend/internal/terms"
	"github.com/pavanyewale/manmokale/backend/internal/user"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
	"github.com/pavanyewale/manmokale/backend/internal/ws"
)

func main() {
	cfgPath := flag.String("config", envOr("CONFIG_PATH", "config/config.yaml"), "config file")
	flag.Parse()

	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stdout, nil)))
	if err := run(*cfgPath); err != nil {
		slog.Error("fatal", "err", err)
		os.Exit(1)
	}
}

func run(cfgPath string) error {
	cfg, err := config.Load(cfgPath)
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	pool, err := db.Open(ctx, cfg.Database.URL, cfg.Database.MaxConns)
	if err != nil {
		return err
	}
	defer pool.Close()
	if err := db.Migrate(ctx, pool); err != nil {
		return err
	}

	catalog, err := i18n.Load(cfg.I18n.StringsFile, cfg.I18n.DefaultLanguage)
	if err != nil {
		return err
	}

	// Suspended and banned accounts: refused on every request.
	blocked := auth.NewBlocklist()
	if err := blocked.Load(ctx, pool); err != nil {
		slog.Error("load blocklist", "err", err)
		os.Exit(1)
	}
	tokens := auth.Tokens{Secret: []byte(cfg.Auth.JWTSecret), TTL: cfg.Auth.TokenTTL, Blocked: blocked}
	store, err := storage.New(cfg.Storage)
	if err != nil {
		slog.Error("storage", "err", err)
		os.Exit(1)
	}
	if store == nil {
		slog.Warn("storage not configured: profile pictures disabled")
	} else if err := store.Check(ctx); err != nil {
		slog.Error("storage check failed: profile pictures will fail", "err", err)
	}
	pct := func(bps int64) string { return strconv.FormatInt(bps/100, 10) }
	tc, err := terms.Load(cfg.Terms.File, map[string]string{
		"app":       "Preetoo",
		"min_age":   strconv.Itoa(cfg.Users.MinAge),
		"talk_cut":  pct(cfg.Wallet.Talk.PlatformCutBps),
		"talk_keep": pct(10000 - cfg.Wallet.Talk.PlatformCutBps),
		"gift_cut":  pct(cfg.Wallet.Gifts.PlatformCutBps),
		"gift_keep": pct(10000 - cfg.Wallet.Gifts.PlatformCutBps),
	})
	if err != nil {
		return err
	}
	placeData, err := places.Load()
	if err != nil {
		slog.Error("load places", "err", err)
		os.Exit(1)
	}
	users := &user.Repo{Pool: pool, AvatarBase: store.PublicBase(), TermsVersion: tc.Version, Places: placeData}
	ledger := &billing.Ledger{Cfg: cfg.Billing, Pool: pool}
	callRepo := &call.Repo{Pool: pool, Billing: cfg.Billing}
	if n, err := callRepo.FailOrphans(ctx); err != nil {
		return err
	} else if n > 0 {
		slog.Warn("closed orphaned calls from previous run", "count", n)
	}

	wallets := wallet.New(cfg.Wallet, pool)
	if n, err := wallets.SettleOrphans(ctx); err != nil {
		return err
	} else if n > 0 {
		slog.Warn("settled gifts from calls of a previous run", "calls", n)
	}

	hub := ws.NewHub()
	var calls *call.Manager
	engine := matching.NewEngine(cfg.Matching,
		func(m matching.Match) { calls.OnMatch(m) },
		func(uid string) {
			slog.Info("match timeout", "user", uid)
			hub.Send(uid, map[string]any{"type": "match.timeout"})
		},
	)
	calls = call.NewManager(callRepo, users, hub, ledger, engine, call.Options{
		LongCallSeconds: cfg.Calls.LongCallSeconds,
		ICEServers:      cfg.Calls.ICEServers,
		OnEnded: func(ctx context.Context, callID string) map[string]map[string]any {
			totals, err := wallets.SettleCall(ctx, callID)
			if err != nil {
				// Left pending: the next restart's SettleOrphans retries.
				slog.Error("settle gifts", "call", callID, "err", err)
				return nil
			}
			out := map[string]map[string]any{}
			for uid, t := range totals {
				out[uid] = map[string]any{"gifts_received": t.Received, "gifts_earned": t.Earned,
					"gifts_sent": t.Sent, "gifts_spent": t.Spent}
			}
			talk, err := wallets.TalkTotals(ctx, callID)
			if err != nil {
				slog.Error("talk totals", "call", callID, "err", err)
			}
			for uid, t := range talk {
				if out[uid] == nil {
					out[uid] = map[string]any{}
				}
				for k, v := range t {
					out[uid][k] = v
				}
			}
			return out
		},
		ChargeMinute: func(ctx context.Context, callID, payer, host string, rate int64, n int) (int64, int64, error) {
			m, err := wallets.ChargeMinute(ctx, callID, payer, host, rate, n)
			if errors.Is(err, wallet.ErrInsufficientFunds) {
				err = call.ErrCantPay
			}
			return m.Balance, m.Earned, err
		},
	})
	if n, err := calls.Restore(ctx, time.Minute); err != nil {
		return err
	} else if n > 0 {
		slog.Warn("restored connected calls from the previous run", "count", n)
	}
	go engine.Run(ctx)

	authH := &auth.Handler{
		OTP: &auth.OTPStore{
			Length: cfg.Auth.OTP.Length, TTL: cfg.Auth.OTP.TTL, Cooldown: cfg.Auth.OTP.Cooldown,
			MaxAttempts: cfg.Auth.OTP.MaxAttempts, Sender: auth.LogSender{}, // TODO: real SMS provider for prod
		},
		Tokens: tokens, Users: users, DevMode: cfg.Auth.OTP.DevMode, TermsVersion: tc.Version,
		Google: &auth.GoogleVerifier{ClientIDs: cfg.Auth.Google.ClientIDs},
	}
	userH := &user.Handler{Repo: users, Store: store, MaxAvatarBytes: cfg.Storage.MaxAvatarBytes, Catalog: catalog, Billing: cfg.Billing, Ledger: ledger,
		MinAge: cfg.Users.MinAge, LocationDecimals: cfg.Users.LocationPrecisionDecimals,
		RateAllowed:      func(rate int64) bool { return cfg.Wallet.Enabled && cfg.Wallet.Talk.Allowed(rate) },
		VideoRateAllowed: func(rate int64) bool { return cfg.Wallet.Enabled && cfg.Wallet.Talk.AllowedVideo(rate) },
		Topics:           cfg.Topics}
	safetyH := &safety.Handler{Pool: pool}
	presence := ws.PresenceSource(func() ws.Presence {
		return ws.Presence{Online: hub.Online(), Talking: calls.ActiveCount() * 2, Searching: engine.WaitingCount()}
	})
	go ws.RunPresence(ctx, hub, presence, 5*time.Second)
	wsH := &ws.Handler{Hub: hub, Tokens: tokens, Users: users, Engine: engine, Calls: calls, Ledger: ledger,
		Catalog: catalog, Presence: presence, Wallet: wallets}
	// Find someone: when no other searcher fits, try someone ready to receive calls.
	engine.SetFallback(wsH.SearchFallback)
	socialSvc := &social.Service{Pool: pool, Users: users, Notify: hub, Gifts: wallets, Paid: wallets,
		MediaSecret: []byte("media-links:" + cfg.Auth.JWTSecret), PeoplePageSize: cfg.Users.PeoplePageSize,
		NewPeopleMax: cfg.Users.NewPeopleMax, NewPeopleWithin: cfg.Users.NewPeopleWithin}
	wsH.Social = socialSvc
	socialH := &social.Handler{Svc: socialSvc}
	storyH := &social.StoryHandler{Svc: socialSvc, Store: store, MaxBytes: cfg.Storage.MaxAvatarBytes}
	mediaH := &social.MediaHandler{Svc: socialSvc, Store: store, MaxImageBytes: cfg.Storage.MaxAvatarBytes, MaxVideoBytes: cfg.Storage.MaxMediaBytes}
	if store != nil {
		go socialSvc.RunStoryExpiry(ctx, store)
	}
	walletH := &wallet.Handler{Svc: wallets, Ledger: ledger}
	roomSvc := &rooms.Service{Pool: pool, Wallet: wallets, Notify: hub, AvatarBase: store.PublicBase(), Cfg: cfg.Rooms}
	if cfg.LiveKit.URL != "" {
		roomSvc.LK = &rooms.LiveKit{URL: cfg.LiveKit.URL, APIURL: cfg.LiveKit.APIURL,
			APIKey: cfg.LiveKit.APIKey, APISecret: cfg.LiveKit.APISecret}
		go roomSvc.Run(ctx)
	} else {
		slog.Info("livekit not configured: rooms are off")
	}
	roomH := &rooms.Handler{Svc: roomSvc}
	adminH := &admin.Handler{Pool: pool, Tokens: tokens, Blocked: blocked, Kick: hub.Kick, Rooms: roomSvc, Store: store,
		ScriptToken: cfg.Wallet.Payouts.AdminToken, AvatarBase: store.PublicBase(),
		Emails: cfg.Admin.Emails, Phones: cfg.Admin.Phones,
		Live: admin.Live{IsOnline: hub.IsOnline, Online: hub.Online, ActiveCalls: calls.ActiveCount, Searching: engine.WaitingCount}}

	r := chi.NewRouter()
	r.Use(middleware.RealIP, middleware.Recoverer, httpx.CORS(cfg.Server.CORSOrigins))
	r.Get("/healthz", func(w http.ResponseWriter, r *http.Request) {
		if err := pool.Ping(r.Context()); err != nil {
			httpx.Error(w, http.StatusServiceUnavailable, "db_down", err.Error())
			return
		}
		httpx.JSON(w, http.StatusOK, map[string]any{
			"ok": true, "online": hub.Online(), "waiting": engine.WaitingCount(), "active_calls": calls.ActiveCount(),
		})
	})
	r.Route("/v1", func(r chi.Router) {
		r.Get("/presence", presence.HandlePresence)
		r.Get("/i18n/languages", catalog.HandleLanguages)
		r.Get("/i18n/strings/{lang}", catalog.HandleStrings)
		r.Get("/terms", tc.Handle)
		r.Get("/theme", cfg.Themes.Handle)
		r.Get("/topics", cfg.Topics.Handle)
		r.Get("/places/countries", placeData.HandleCountries)
		r.Get("/places/states", placeData.HandleStates)
		r.Get("/places/cities", placeData.HandleCities)
		r.Post("/auth/otp/request", authH.RequestOTP)
		r.Post("/auth/otp/verify", authH.VerifyOTP)
		r.Post("/auth/google", authH.GoogleLogin)
		r.Get("/ws", wsH.ServeHTTP)
		// Paid chat media: the signed link is the permission (players send no token).
		r.Get("/media/{msg}", mediaH.Serve)
		r.Get("/story-media/{id}", storyH.Serve)
		// The admin app's API: admin accounts, or bearer PAYOUT_ADMIN_TOKEN for scripts.
		r.Route("/admin", func(r chi.Router) {
			r.Use(adminH.Guard)
			r.Get("/me", adminH.Me)
			r.Get("/stats", adminH.Stats)
			r.Get("/users", adminH.Users)
			r.Get("/users/{id}", adminH.UserDetail)
			r.Post("/users/{id}/status", adminH.SetStatus)
			r.Post("/users/{id}/admin", adminH.SetAdmin)
			r.Post("/users/{id}/delete", adminH.DeleteUser)
			r.Get("/reports", adminH.Reports)
			r.Post("/reports/{id}", adminH.SetReport)
			r.Get("/rooms", adminH.LiveRooms)
			r.Post("/rooms/{id}/end", adminH.EndRoom)
			r.Get("/payouts", walletH.AdminPayouts)
			r.Post("/payouts/{id}", walletH.AdminSetPayout)
		})

		r.Group(func(r chi.Router) {
			r.Use(tokens.Middleware)
			r.Get("/me", userH.GetMe)
			r.Put("/me", userH.UpdateMe)
			r.Post("/me/terms", userH.AcceptTerms)
			r.Put("/me/location", userH.UpdateLocation)
			r.Put("/me/talk", userH.UpdateTalk)
			r.Put("/me/topics", userH.UpdateTopics)
			r.Get("/me/city-guess", userH.GuessCity)
			r.Get("/people", socialH.People)
			r.Get("/people/new", socialH.NewPeople)
			r.Get("/people/suggested", socialH.Suggested)
			r.Get("/me/recent-calls", socialH.RecentCalls)
			r.Get("/users/{id}/profile", socialH.Profile)
			r.Get("/me/stories", storyH.Mine)
			r.Post("/me/stories", storyH.Add)
			r.Delete("/me/stories/{id}", storyH.Delete)
			r.Post("/stories/{id}/seen", storyH.Seen)
			r.Post("/stories/{id}/unlock", storyH.Unlock)
			r.Get("/rooms", roomH.List)
			r.Post("/rooms", roomH.Create)
			r.With(roomH.IDs).Get("/rooms/{id}", roomH.Get)
			r.With(roomH.IDs).Post("/rooms/{id}/join", roomH.Join)
			r.With(roomH.IDs).Post("/rooms/{id}/leave", roomH.Leave)
			r.With(roomH.IDs).Post("/rooms/{id}/end", roomH.End)
			r.With(roomH.IDs).Post("/rooms/{id}/hand", roomH.Hand)
			r.With(roomH.IDs).Post("/rooms/{id}/members/{user}/role", roomH.Role)
			r.With(roomH.IDs).Post("/rooms/{id}/members/{user}/kick", roomH.Kick)
			r.With(roomH.IDs).Post("/rooms/{id}/react", roomH.React)
			r.With(roomH.IDs).Post("/rooms/{id}/gift", roomH.Gift)
			r.With(roomH.IDs).Post("/rooms/{id}/chat", roomH.Chat)
			r.With(roomH.IDs).Get("/rooms/{id}/gifts", roomH.Gifters)
			r.With(roomH.IDs).Post("/rooms/{id}/requests/{user}/approve", roomH.Approve)
			r.With(roomH.IDs).Post("/rooms/{id}/requests/{user}/reject", roomH.Reject)
			r.With(roomH.IDs).Post("/rooms/{id}/members/{user}/lower", roomH.Lower)
			r.Get("/me/stats", userH.GetStats)
			r.Post("/me/avatar", userH.UploadAvatar)
			r.Delete("/me/avatar", userH.DeleteAvatar)
			r.Get("/wallet", walletH.Get)
			r.Post("/wallet/orders", walletH.CreateOrder)
			r.Post("/wallet/orders/{id}/verify", walletH.Verify)
			r.Post("/wallet/orders/{id}/cancel", walletH.Cancel)
			r.Post("/payments/dummy/charge", walletH.DummyCharge)
			r.Post("/wallet/payouts", walletH.RequestPayout)
			r.Post("/wallet/payouts/{id}/cancel", walletH.CancelPayout)
			r.Get("/friends", socialH.List)
			r.Put("/friends/calls", socialH.SetCalls)
			r.Get("/friends/{id}", socialH.Status)
			r.Post("/friends/{id}", socialH.Request)
			r.Post("/friends/{id}/accept", socialH.Accept)
			r.Delete("/friends/{id}", socialH.Remove)
			r.Get("/chats/{id}/messages", socialH.Messages)
			r.Post("/chats/{id}/messages", socialH.Send)
			r.Post("/chats/{id}/read", socialH.Read)
			r.Post("/chats/{id}/gifts", socialH.Gift)
			r.Post("/chats/{id}/gift-requests", socialH.RequestGift)
			r.Post("/chats/{id}/gift-requests/{msg}/{action}", socialH.AnswerGiftRequest)
			r.Post("/chats/{id}/media", mediaH.Send)
			r.Post("/chats/{id}/media/{msg}/unlock", mediaH.Unlock)
			r.Post("/users/{id}/block", safetyH.Block)
			r.Post("/users/{id}/report", safetyH.Report)
		})
	})

	srv := &http.Server{Addr: cfg.Server.Addr, Handler: r, ReadHeaderTimeout: 10 * time.Second}
	go func() {
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutdown)
	}()
	slog.Info("listening", "addr", cfg.Server.Addr, "env", cfg.Server.Env, "billing", cfg.Billing.Enabled)
	if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	return nil
}

func envOr(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}
