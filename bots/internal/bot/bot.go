// Package bot runs one AI account: log in, stay online, search, talk, repeat.
package bot

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"sync"
	"time"

	"github.com/coder/websocket"

	"github.com/pavanyewale/manmokale/bots/internal/api"
	"github.com/pavanyewale/manmokale/bots/internal/brain"
	"github.com/pavanyewale/manmokale/bots/internal/config"
	"github.com/pavanyewale/manmokale/bots/internal/rtc"
)

type Bot struct {
	cfg    *config.Config
	acct   config.Account
	api    *api.Client
	brain  *brain.Brain
	tokens *TokenStore
	log    *slog.Logger

	token string
	conn  *websocket.Conn
	wmu   sync.Mutex

	cmu  sync.Mutex
	call *Call // current call
}

func (b *Bot) current() *Call {
	b.cmu.Lock()
	defer b.cmu.Unlock()
	return b.call
}

func (b *Bot) setCall(c *Call) {
	b.cmu.Lock()
	defer b.cmu.Unlock()
	b.call = c
}

func New(cfg *config.Config, acct config.Account, b *brain.Brain, tokens *TokenStore) *Bot {
	return &Bot{
		cfg: cfg, acct: acct, api: api.New(cfg.Server), brain: b, tokens: tokens,
		log: slog.With("bot", acct.Name),
	}
}

// Run keeps the bot online until ctx ends, reconnecting with backoff.
func (b *Bot) Run(ctx context.Context) {
	backoff := time.Second
	for ctx.Err() == nil {
		err := b.session(ctx)
		if ctx.Err() != nil {
			return
		}
		b.log.Warn("offline, retrying", "err", err, "in", backoff)
		select {
		case <-ctx.Done():
			return
		case <-time.After(backoff):
		}
		backoff = min(backoff*2, time.Minute)
		if err == nil {
			backoff = time.Second
		}
	}
}

func (b *Bot) session(ctx context.Context) error {
	if err := b.login(ctx); err != nil {
		return err
	}
	conn, _, err := websocket.Dial(ctx, b.api.WSURL(b.token), nil)
	if err != nil {
		return err
	}
	conn.SetReadLimit(1 << 20)
	b.wmu.Lock()
	b.conn = conn
	b.wmu.Unlock()
	defer func() {
		b.endCall()
		b.wmu.Lock()
		b.conn = nil
		b.wmu.Unlock()
		conn.Close(websocket.StatusNormalClosure, "bye")
	}()
	b.log.Info("online")
	b.search()

	for {
		_, data, err := conn.Read(ctx)
		if err != nil {
			return err
		}
		var m inbound
		if json.Unmarshal(data, &m) != nil {
			continue
		}
		b.handle(ctx, m, data)
	}
}

func (b *Bot) login(ctx context.Context) error {
	tok := b.acct.Token
	if tok == "" {
		tok = b.tokens.Get(b.acct.ID())
	}
	if tok != "" {
		if err := b.api.Me(ctx, tok); err != nil {
			var he *api.Error
			if !errors.As(err, &he) || he.Status != 401 {
				return err // server unreachable: keep the token and retry later
			}
			tok = "" // expired
		}
	}
	if tok == "" {
		if b.acct.Phone == "" {
			return errors.New("token rejected and no phone to log in with")
		}
		t, err := b.api.LoginDevOTP(ctx, b.acct.Phone)
		if err != nil {
			return err
		}
		tok = t
		b.tokens.Put(b.acct.ID(), tok)
	}
	b.token = tok
	err := b.api.UpdateProfile(ctx, tok, api.Profile{
		DisplayName: b.acct.Name + AISuffix, Gender: "female", BirthYear: b.acct.BirthYear,
		UILanguage: b.acct.UILanguage, Languages: b.acct.Languages,
	})
	if err != nil {
		return err
	}
	if b.acct.Lat != nil && b.acct.Lng != nil {
		_ = b.api.UpdateLocation(ctx, tok, *b.acct.Lat, *b.acct.Lng)
	}
	return nil
}

type inbound struct {
	Type   string          `json:"type"`
	CallID string          `json:"call_id"`
	Code   string          `json:"code"`
	Role   string          `json:"role"`
	Data   json.RawMessage `json:"data"`
	Peer   struct {
		ID          string `json:"id"`
		DisplayName string `json:"display_name"`
		Gender      string `json:"gender"`
	} `json:"peer"`
	CommonLanguages []string        `json:"common_languages"`
	ICEServers      []rtc.ICEServer `json:"ice_servers"`
	Duration        int             `json:"duration_seconds"`
}

func (b *Bot) handle(ctx context.Context, m inbound, raw []byte) {
	switch m.Type {
	case "match.found":
		b.endCall()
		b.log.Info("matched", "call", m.CallID, "peer", m.Peer.DisplayName, "role", m.Role, "languages", m.CommonLanguages)
		c, err := newCall(ctx, b, m)
		if err != nil {
			b.log.Error("call setup failed", "err", err)
			b.send(map[string]any{"type": "call.end", "call_id": m.CallID})
			return
		}
		b.setCall(c)
	case "signal":
		if c := b.current(); c != nil && c.id == m.CallID {
			if err := c.peer.HandleSignal(m.Data); err != nil {
				b.log.Warn("signal", "err", err)
			}
		}
	case "call.started":
		if c := b.current(); c != nil && c.id == m.CallID {
			c.started()
		}
	case "call.ended":
		if c := b.current(); c == nil {
			b.searchAfter(ctx, b.cfg.Talk.RestBetweenCalls) // an old call we no longer had
		} else if c.id == m.CallID {
			b.log.Info("call ended", "call", m.CallID, "seconds", m.Duration)
			b.endCall()
			b.searchAfter(ctx, b.cfg.Talk.RestBetweenCalls)
		}
	case "call.resumed":
		// The server has a call we don't know (we restarted mid-call): end it.
		if c := b.current(); c == nil || c.id != m.CallID {
			b.send(map[string]any{"type": "call.end", "call_id": m.CallID})
			b.searchAfter(ctx, 2*time.Second)
		}
	case "match.timeout", "match.retry":
		if b.current() == nil {
			b.search()
		}
	case "match.error":
		b.log.Warn("match error", "code", m.Code)
		if c := b.current(); c == nil {
			// already_in_call after a restart: the server is still holding our
			// old call for its disconnect grace (15 s); try again after it.
			b.searchAfter(ctx, 20*time.Second)
		}
	}
}

func (b *Bot) search() {
	b.send(map[string]any{
		"type": "match.request", "want": b.acct.Want, "languages": b.acct.Languages, "max_distance_km": 0,
	})
}

// searchAfter re-queues after a pause; the request goes out on the read loop's socket.
func (b *Bot) searchAfter(ctx context.Context, d time.Duration) {
	b.wmu.Lock()
	conn := b.conn
	b.wmu.Unlock()
	time.AfterFunc(d, func() {
		b.wmu.Lock()
		same := b.conn == conn
		b.wmu.Unlock()
		if ctx.Err() == nil && same && b.current() == nil {
			b.search()
		}
	})
}

func (b *Bot) endCall() {
	b.cmu.Lock()
	c := b.call
	b.call = nil
	b.cmu.Unlock()
	if c != nil {
		c.close()
	}
}

func (b *Bot) send(v any) {
	data, _ := json.Marshal(v)
	b.wmu.Lock()
	defer b.wmu.Unlock()
	if b.conn == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := b.conn.Write(ctx, websocket.MessageText, data); err != nil {
		b.log.Warn("ws write", "err", err)
	}
}
