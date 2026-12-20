package ws

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"github.com/coder/websocket"

	"github.com/pavanyewale/manmokale/backend/internal/auth"
	"github.com/pavanyewale/manmokale/backend/internal/billing"
	"github.com/pavanyewale/manmokale/backend/internal/call"
	"github.com/pavanyewale/manmokale/backend/internal/i18n"
	"github.com/pavanyewale/manmokale/backend/internal/matching"
	"github.com/pavanyewale/manmokale/backend/internal/social"
	"github.com/pavanyewale/manmokale/backend/internal/user"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
)

// Inbound message from the app.
type inbound struct {
	Type   string          `json:"type"`
	CallID string          `json:"call_id,omitempty"`
	Data   json.RawMessage `json:"data,omitempty"`
	// match.request
	Want          string   `json:"want,omitempty"`
	Languages     []string `json:"languages,omitempty"`
	MaxDistanceKm float64  `json:"max_distance_km,omitempty"`
	// call.react
	Emoji string `json:"emoji,omitempty"`
	// gift.send
	GiftID string `json:"gift_id,omitempty"`
	// friend.call (user_id) and ring.accept / ring.decline / ring.cancel (ring_id)
	UserID string `json:"user_id,omitempty"`
	RingID string `json:"ring_id,omitempty"`
	// friend.call: a video call
	Video bool `json:"video,omitempty"`
	// call.video_answer
	Accept bool `json:"accept,omitempty"`
	// match.offer_accept / match.offer_decline
	OfferID string `json:"offer_id,omitempty"`
}

type Handler struct {
	Hub     *Hub
	Tokens  auth.Tokens
	Users   *user.Repo
	Engine  *matching.Engine
	Calls   *call.Manager
	Ledger  *billing.Ledger
	Catalog *i18n.Catalog
	Wallet  *wallet.Service // nil = gifts off
	Social  *social.Service
	// Optional: sends the current presence to each client as it connects.
	Presence PresenceSource

	rings  rings  // friend calls ringing now
	offers offers // Find someone: paid receivers waiting for the searcher's yes
}

func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	uid, err := h.Tokens.Verify(auth.TokenFromRequest(r))
	if err != nil {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	// Mobile apps don't send a browser Origin; auth is the token.
	conn, err := websocket.Accept(w, r, &websocket.AcceptOptions{InsecureSkipVerify: true})
	if err != nil {
		return
	}
	conn.SetReadLimit(64 << 10)

	c := &client{userID: uid, send: make(chan []byte, 64), done: make(chan struct{})}
	h.Hub.register(c)
	h.Calls.UserConnected(uid)
	if h.Presence != nil {
		h.Hub.Send(uid, h.Presence.message())
	}
	slog.Debug("ws connected", "user", uid)

	ctx, cancel := context.WithCancel(r.Context())
	go func() {
		select {
		case <-c.done:
			if c.replaced.Load() {
				slog.Info("ws replaced by a newer connection", "user", uid)
				_ = conn.Close(StatusReplaced, "opened in another tab or device")
			}
		case <-ctx.Done():
		}
		cancel()
	}()
	go h.writeLoop(ctx, conn, c)
	h.readLoop(ctx, conn, uid)

	c.close()
	cancel()
	if h.Hub.unregister(c) {
		h.Engine.Cancel(uid)
		h.offers.take(uid, "")
		h.Calls.UserDisconnected(uid)
		// A friend call can't ring someone who left, nor wait for a caller who did.
		if g := h.rings.take("", uid); g != nil {
			h.ringEnded(g, "gone")
		}
	}
	_ = conn.Close(websocket.StatusNormalClosure, "")
	slog.Debug("ws disconnected", "user", uid)
}

func (h *Handler) writeLoop(ctx context.Context, conn *websocket.Conn, c *client) {
	ping := time.NewTicker(25 * time.Second)
	defer ping.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case b := <-c.send:
			wctx, cancel := context.WithTimeout(ctx, 10*time.Second)
			err := conn.Write(wctx, websocket.MessageText, b)
			cancel()
			if err != nil {
				c.close()
				return
			}
		case <-ping.C:
			pctx, cancel := context.WithTimeout(ctx, 10*time.Second)
			err := conn.Ping(pctx)
			cancel()
			if err != nil {
				c.close()
				return
			}
		}
	}
}

func (h *Handler) readLoop(ctx context.Context, conn *websocket.Conn, uid string) {
	// Reactions: a burst of reactBurst, then one per reactEvery.
	const reactBurst, reactEvery = 8, 250 * time.Millisecond
	reactTokens, reactAt := float64(reactBurst), time.Now()
	for {
		_, b, err := conn.Read(ctx)
		if err != nil {
			return
		}
		var m inbound
		if err := json.Unmarshal(b, &m); err != nil {
			h.Hub.Send(uid, map[string]any{"type": "error", "code": "bad_message"})
			continue
		}
		switch m.Type {
		case "ping":
			h.Hub.Send(uid, map[string]any{"type": "pong"})
		case "match.request":
			h.requestMatch(ctx, uid, m)
		case "match.cancel":
			slog.Info("match cancelled", "user", uid)
			h.Engine.Cancel(uid)
			h.stopSearch(uid)
			h.Hub.Send(uid, map[string]any{"type": "match.cancelled"})
		case "match.offer_accept", "match.offer_decline":
			h.answerOffer(ctx, uid, m.OfferID, m.Type == "match.offer_accept")
		case "signal":
			h.Calls.Signal(uid, m.CallID, m.Data)
		case "call.connected":
			h.Calls.Connected(uid, m.CallID)
		case "call.end":
			h.Calls.EndFor(uid, m.CallID, "hangup")
		case "call.react":
			now := time.Now()
			reactTokens = min(reactBurst, reactTokens+float64(now.Sub(reactAt))/float64(reactEvery))
			reactAt = now
			if reactTokens < 1 {
				continue
			}
			if h.Calls.React(uid, m.CallID, m.Emoji) {
				reactTokens--
			}
		case "friend.request":
			h.friendRequest(ctx, uid, m.CallID)
		case "friend.call":
			h.startRing(ctx, uid, m.UserID, m.Video)
		case "call.video_request":
			if err := h.Calls.VideoRequest(uid, m.CallID); err != nil {
				h.Hub.Send(uid, map[string]any{"type": "call.video_declined", "call_id": m.CallID, "code": err.Error()})
			}
		case "call.video_answer":
			h.Calls.VideoAnswer(uid, m.CallID, m.Accept)
		case "ring.accept", "ring.decline", "ring.cancel":
			h.answerRing(ctx, uid, m.RingID, strings.TrimPrefix(m.Type, "ring."))
		case "gift.dismiss":
			// The receiver removed the pinned gift: clear it on the sender's screen too.
			if peer, ok := h.Calls.LivePeer(uid, m.CallID); ok {
				h.Hub.Send(peer, map[string]any{"type": "gift.dismissed", "call_id": m.CallID})
			}
		case "gift.send":
			h.sendGift(ctx, uid, m)
		case "call.diag":
			// Client-side WebRTC health (connection state, audio bytes in/out),
			// so "no voice" reports can be diagnosed from the server logs.
			if len(m.Data) <= 2048 {
				slog.Info("call diag", "user", uid, "call", m.CallID, "data", m.Data)
			}
		default:
			h.Hub.Send(uid, map[string]any{"type": "error", "code": "unknown_type"})
		}
	}
}

func (h *Handler) matchError(uid, code string) {
	slog.Info("match refused", "user", uid, "code", code)
	h.Hub.Send(uid, map[string]any{"type": "match.error", "code": code})
}

func (h *Handler) requestMatch(ctx context.Context, uid string, m inbound) {
	h.stopSearch(uid) // a new search replaces whatever the last one was doing
	if h.Calls.InCall(uid) {
		h.matchError(uid, "already_in_call")
		return
	}
	p, err := h.Users.MatchProfile(ctx, uid)
	if err != nil {
		slog.Error("match profile", "user", uid, "err", err)
		h.matchError(uid, "internal")
		return
	}
	if p.Status != "active" {
		h.matchError(uid, "account_suspended")
		return
	}
	if p.Gender == "" || len(p.Languages) == 0 {
		h.matchError(uid, "profile_incomplete")
		return
	}
	if _, err := h.Ledger.Authorize(ctx, uid, p.Gender); err != nil {
		if errors.Is(err, billing.ErrInsufficientBalance) {
			h.matchError(uid, "insufficient_balance")
		} else {
			h.matchError(uid, "internal")
		}
		return
	}

	langs := make([]string, 0, len(m.Languages))
	for _, l := range m.Languages {
		if h.Catalog.IsTalkLanguage(l) {
			langs = append(langs, l)
		}
	}
	if len(langs) == 0 {
		langs = p.Languages
	}
	want := matching.Gender(m.Want)
	if want == "" {
		want = matching.Any
	}
	if !want.ValidWant() {
		h.matchError(uid, "invalid_preference")
		return
	}
	t := &matching.Ticket{
		UserID: uid, Gender: matching.Gender(p.Gender), Want: want, Languages: langs,
		Lat: p.Lat, Lng: p.Lng, MaxDistanceKm: max(m.MaxDistanceKm, 0), Blocked: p.Blocked,
	}
	slog.Info("match request", "user", uid, "gender", p.Gender, "want", want, "languages", langs,
		"has_location", p.Lat != nil, "max_distance_km", t.MaxDistanceKm, "waiting_before", h.Engine.WaitingCount())
	// Tell the client first: Enqueue may match (and send match.found) immediately.
	h.Hub.Send(uid, map[string]any{"type": "match.searching"})
	if err := h.Engine.Enqueue(t); err != nil {
		h.matchError(uid, "invalid_preference")
	}
}

// sendGift charges the sender and shows the gift to both people right away;
// the receiver's share is credited when the call ends.
func (h *Handler) sendGift(ctx context.Context, uid string, m inbound) {
	fail := func(code string) {
		h.Hub.Send(uid, map[string]any{"type": "gift.error", "call_id": m.CallID, "gift_id": m.GiftID, "code": code})
	}
	if h.Wallet == nil {
		fail("gifts_disabled")
		return
	}
	peer, ok := h.Calls.LivePeer(uid, m.CallID)
	if !ok {
		fail("not_in_call")
		return
	}
	g, err := h.Wallet.SendGift(ctx, m.CallID, uid, peer, m.GiftID)
	switch {
	case errors.Is(err, wallet.ErrInsufficientFunds):
		fail("insufficient_balance")
		return
	case errors.Is(err, wallet.ErrUnknownGift):
		fail("unknown_gift")
		return
	case errors.Is(err, wallet.ErrDisabled):
		fail("gifts_disabled")
		return
	case err != nil:
		slog.Error("send gift", "user", uid, "call", m.CallID, "err", err)
		fail("internal_error")
		return
	}
	slog.Info("gift sent", "call", m.CallID, "from", uid, "to", peer, "gift", g.GiftID, "price", g.Price)
	h.Hub.Send(uid, map[string]any{"type": "gift.sent", "call_id": m.CallID, "gift": g, "balance": g.Balance})
	h.Hub.Send(peer, map[string]any{"type": "gift.received", "call_id": m.CallID, "gift": g})
}

// friendRequest: "add friend" during a call. The other person is whoever
// the caller is talking to right now; both must agree to become friends.
func (h *Handler) friendRequest(ctx context.Context, uid, callID string) {
	peer, ok := h.Calls.LivePeer(uid, callID)
	if !ok || h.Social == nil {
		h.Hub.Send(uid, map[string]any{"type": "friend.error", "call_id": callID, "code": "not_in_call"})
		return
	}
	st, err := h.Social.Request(ctx, uid, peer)
	if err != nil {
		code := "internal_error"
		if errors.Is(err, social.ErrBlocked) {
			code = "blocked"
		} else {
			slog.Error("friend request", "user", uid, "err", err)
		}
		h.Hub.Send(uid, map[string]any{"type": "friend.error", "call_id": callID, "code": code})
		return
	}
	slog.Info("friend request", "call", callID, "from", uid, "to", peer, "status", st)
	h.Hub.Send(uid, map[string]any{"type": "friend.status", "call_id": callID, "user_id": peer, "status": st})
}
