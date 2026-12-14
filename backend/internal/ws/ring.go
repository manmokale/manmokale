package ws

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"log/slog"
	"sync"
	"time"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
	"github.com/pavanyewale/manmokale/backend/internal/matching"
	"github.com/pavanyewale/manmokale/backend/internal/social"
)

// RingTimeout is how long a friend call rings before it counts as missed.
const RingTimeout = 30 * time.Second

// Someone calling a friend, or a public profile, directly, before it is
// answered. Once the callee accepts, it becomes an ordinary call
// (call.Manager.OnMatch), so gifts and the rest work as for a matched call.
// If the callee charges for talk, the caller pays their rate, fixed when the
// ring starts, by the minute.
type ring struct {
	id, from, to string
	rate         int64
	video        bool
	timer        *time.Timer
}

type rings struct {
	mu     sync.Mutex
	byID   map[string]*ring
	byUser map[string]*ring // both ends
}

func (r *rings) busy(uid string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	_, ok := r.byUser[uid]
	return ok
}

// add registers a ring unless either person is already in one; onTimeout
// runs if nobody answers in time.
func (r *rings) add(g *ring, onTimeout func()) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.byID == nil {
		r.byID, r.byUser = map[string]*ring{}, map[string]*ring{}
	}
	if r.byUser[g.from] != nil || r.byUser[g.to] != nil {
		return false
	}
	r.byID[g.id], r.byUser[g.from], r.byUser[g.to] = g, g, g
	g.timer = time.AfterFunc(RingTimeout, onTimeout)
	return true
}

// role returns "from" or "to" for uid's part in ring id, or "".
func (r *rings) role(id, uid string) string {
	r.mu.Lock()
	defer r.mu.Unlock()
	g := r.byID[id]
	switch {
	case g == nil:
		return ""
	case g.from == uid:
		return "from"
	case g.to == uid:
		return "to"
	}
	return ""
}

// take removes and returns a ring if uid is one of its ends (by id, or any
// ring of uid's when id is empty).
func (r *rings) take(id, uid string) *ring {
	r.mu.Lock()
	defer r.mu.Unlock()
	g := r.byUser[uid]
	if g == nil || (id != "" && g.id != id) {
		return nil
	}
	if g.timer != nil {
		g.timer.Stop()
	}
	delete(r.byID, g.id)
	delete(r.byUser, g.from)
	delete(r.byUser, g.to)
	return g
}

func (h *Handler) ringError(uid, to, code string) {
	slog.Info("friend call refused", "from", uid, "to", to, "code", code)
	h.Hub.Send(uid, map[string]any{"type": "ring.error", "user_id": to, "code": code})
}

func (h *Handler) ringEnded(g *ring, reason string) {
	slog.Info("friend call ended", "ring", g.id, "from", g.from, "to", g.to, "reason", reason)
	for _, u := range []string{g.from, g.to} {
		h.Hub.Send(u, map[string]any{"type": "ring.ended", "ring_id": g.id, "reason": reason})
	}
}

// startRing: uid calls "to" directly ("friend.call"): a friend, or anyone
// with a public profile. A video call needs them to take video calls, and
// costs their video rate.
func (h *Handler) startRing(ctx context.Context, uid, to string, video bool) {
	if h.Social == nil || to == "" || to == uid {
		h.ringError(uid, to, "bad_request")
		return
	}
	st, err := h.Social.Status(ctx, uid, to)
	if err != nil {
		slog.Error("friend call status", "err", err)
		h.ringError(uid, to, "internal_error")
		return
	}
	if st != social.StatusFriends {
		public, err := h.Social.IsPublic(ctx, to)
		if err != nil || !public {
			h.ringError(uid, to, "not_friends")
			return
		}
	}
	if h.Calls.InCall(uid) || h.rings.busy(uid) {
		h.ringError(uid, to, "already_in_call")
		return
	}
	if open, err := h.Social.CallsOpen(ctx, to); err != nil || !open {
		h.ringError(uid, to, "ring_unavailable")
		return
	}
	if !h.Hub.IsOnline(to) {
		h.ringError(uid, to, "ring_offline")
		return
	}
	if h.Calls.InCall(to) || h.rings.busy(to) {
		h.ringError(uid, to, "ring_busy")
		return
	}
	p, err := h.Users.MatchProfile(ctx, uid)
	if err != nil {
		h.ringError(uid, to, "internal_error")
		return
	}
	if p.Status != "active" {
		h.ringError(uid, to, "account_suspended")
		return
	}
	if _, blocked := p.Blocked[to]; blocked {
		h.ringError(uid, to, "ring_unavailable")
		return
	}
	me, err1 := h.Users.Public(ctx, uid)
	them, err2 := h.Users.Public(ctx, to)
	if err1 != nil || err2 != nil {
		h.ringError(uid, to, "internal_error")
		return
	}
	if video && !them.VideoCalls {
		h.ringError(uid, to, "video_unavailable")
		return
	}
	rate := them.RatePerMinute
	if video {
		rate = them.VideoRatePerMinute
	}
	if h.Wallet == nil || !h.Wallet.Cfg.Enabled || !h.Wallet.Cfg.Talk.Enabled {
		rate = 0
	}
	if rate > 0 {
		// The first minute is charged as soon as the call connects.
		if bal, err := h.Ledger.Balance(ctx, uid); err != nil {
			h.ringError(uid, to, "internal_error")
			return
		} else if bal < rate {
			h.ringError(uid, to, "insufficient_balance")
			return
		}
	} else if _, err := h.Ledger.Authorize(ctx, uid, p.Gender); err != nil {
		if errors.Is(err, billing.ErrInsufficientBalance) {
			h.ringError(uid, to, "insufficient_balance")
		} else {
			h.ringError(uid, to, "internal_error")
		}
		return
	}

	g := &ring{id: newID(), from: uid, to: to, rate: rate, video: video}
	if !h.rings.add(g, func() {
		if h.rings.take(g.id, g.to) != nil {
			h.ringEnded(g, "missed")
		}
	}) {
		h.ringError(uid, to, "ring_busy")
		return
	}
	slog.Info("friend call ringing", "ring", g.id, "from", uid, "to", to, "rate", rate, "video", video)
	h.Hub.Send(uid, map[string]any{"type": "ring.outgoing", "ring_id": g.id, "peer": them, "rate_per_minute": rate,
		"video": video})
	h.Hub.Send(to, map[string]any{"type": "ring.incoming", "ring_id": g.id, "from": me, "rate_per_minute": rate,
		"friend": st == social.StatusFriends, "video": video})
}

// answerRing: the callee accepts or declines; the caller can cancel.
func (h *Handler) answerRing(ctx context.Context, uid, id, action string) {
	role := h.rings.role(id, uid)
	allowed := (action == "cancel" && role == "from") ||
		((action == "accept" || action == "decline") && role == "to")
	var g *ring
	if allowed {
		g = h.rings.take(id, uid)
	}
	if g == nil {
		h.Hub.Send(uid, map[string]any{"type": "ring.ended", "ring_id": id, "reason": "gone"})
		return
	}
	switch action {
	case "cancel":
		h.ringEnded(g, "cancelled")
	case "decline":
		h.ringEnded(g, "declined")
	default:
		h.connectRing(ctx, g)
	}
}

// connectRing turns an accepted ring into a call.
func (h *Handler) connectRing(ctx context.Context, g *ring) {
	if h.Calls.InCall(g.from) || h.Calls.InCall(g.to) {
		h.ringEnded(g, "busy")
		return
	}
	a, errA := h.Users.MatchProfile(ctx, g.from)
	b, errB := h.Users.MatchProfile(ctx, g.to)
	if errA != nil || errB != nil {
		h.ringEnded(g, "internal_error")
		return
	}
	// Neither should stay in the stranger queue.
	h.Engine.Cancel(g.from)
	h.Engine.Cancel(g.to)
	h.Hub.Send(g.from, map[string]any{"type": "ring.accepted", "ring_id": g.id})
	h.Hub.Send(g.to, map[string]any{"type": "ring.accepted", "ring_id": g.id})
	slog.Info("friend call accepted", "ring", g.id, "from", g.from, "to", g.to)
	h.Calls.OnMatch(matching.Match{
		A: &matching.Ticket{UserID: a.ID, Gender: matching.Gender(a.Gender), Languages: a.Languages,
			EnqueuedAt: time.Now()},
		B:               &matching.Ticket{UserID: b.ID, Gender: matching.Gender(b.Gender), Languages: b.Languages},
		CommonLanguages: common(a.Languages, b.Languages),
		Rate:            g.rate,
		Payer:           g.from,
		Video:           g.video,
		Direct:          true,
	})
}

// common returns a's languages that b also speaks, in a's order.
func common(a, b []string) []string {
	out := []string{}
	for _, x := range a {
		for _, y := range b {
			if x == y {
				out = append(out, x)
				break
			}
		}
	}
	return out
}

func newID() string {
	b := make([]byte, 12)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}
