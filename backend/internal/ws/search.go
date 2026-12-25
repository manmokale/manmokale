package ws

import (
	"context"
	"log/slog"
	"sort"
	"sync"
	"time"

	"github.com/pavanyewale/manmokale/backend/internal/matching"
)

// Find someone, beyond other searchers: when no searcher fits, someone ready
// to receive calls (public profile, taking calls, online, not busy) who suits
// the searcher's preferences is tried. A free one is rung at once; for one
// who charges, the searcher is asked first (match.offer, then
// match.offer_accept / match.offer_decline). The ring is an ordinary direct
// call: they accept or decline. If it doesn't become a call, the searcher
// goes back to searching and that person isn't offered again this search.

// OfferTimeout is how long a searcher has to answer "found someone, call?".
const OfferTimeout = 30 * time.Second

// offer: a paid receiver found for a searcher, waiting for their answer.
type offer struct {
	id    string
	t     *matching.Ticket
	to    string
	rate  int64
	timer *time.Timer
}

type offers struct {
	mu     sync.Mutex
	byUser map[string]*offer // by searcher
	trying map[string]bool   // a fallback looking for a receiver for this searcher now
}

// try marks a lookup for uid as running; false if one already is.
func (o *offers) try(uid string) bool {
	o.mu.Lock()
	defer o.mu.Unlock()
	if o.trying == nil {
		o.trying = map[string]bool{}
	}
	if o.trying[uid] {
		return false
	}
	o.trying[uid] = true
	return true
}

func (o *offers) done(uid string) {
	o.mu.Lock()
	defer o.mu.Unlock()
	delete(o.trying, uid)
}

func (o *offers) add(f *offer) {
	o.mu.Lock()
	defer o.mu.Unlock()
	if o.byUser == nil {
		o.byUser = map[string]*offer{}
	}
	o.byUser[f.t.UserID] = f
}

// take removes and returns uid's offer (only offer id, unless id is "").
func (o *offers) take(uid, id string) *offer {
	o.mu.Lock()
	defer o.mu.Unlock()
	f := o.byUser[uid]
	if f == nil || (id != "" && f.id != id) {
		return nil
	}
	if f.timer != nil {
		f.timer.Stop()
	}
	delete(o.byUser, uid)
	return f
}

// SearchFallback is the matching engine's fallback: no searcher fits t, so
// look for someone ready to receive calls. One lookup per searcher at a time.
func (h *Handler) SearchFallback(t *matching.Ticket) {
	if !h.offers.try(t.UserID) {
		return
	}
	go func() {
		defer h.offers.done(t.UserID)
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		h.offerReceiver(ctx, t)
	}()
}

// offerReceiver finds the best receiver for t and rings them (free) or asks
// t first (paid). Leaves t waiting if there is nobody.
func (h *Handler) offerReceiver(ctx context.Context, t *matching.Ticket) {
	var ids []string
	for _, id := range h.Hub.OnlineIDs() {
		if id == t.UserID || h.Engine.IsWaiting(id) || h.Calls.InCall(id) || h.rings.busy(id) {
			continue // searching themselves (their own preferences apply), or busy
		}
		ids = append(ids, id)
	}
	if len(ids) == 0 {
		return
	}
	rs, err := h.Users.Receivers(ctx, ids)
	if err != nil {
		slog.Error("find receivers", "user", t.UserID, "err", err)
		return
	}
	type cand struct {
		r     matching.Receiver
		score float64
	}
	var cs []cand
	for _, x := range rs {
		r := matching.Receiver{UserID: x.ID, Gender: matching.Gender(x.Gender), Languages: x.Languages,
			Lat: x.Lat, Lng: x.Lng, Rate: x.Rate}
		if !h.talkEnabled() {
			r.Rate = 0
		}
		if s, ok := h.Engine.ReceiverFit(t, r); ok {
			cs = append(cs, cand{r, s})
		}
	}
	sort.Slice(cs, func(i, j int) bool { return cs[i].score > cs[j].score })
	for _, c := range cs {
		if c.r.Rate > 0 {
			// Only offer someone they can afford a first minute with.
			if bal, err := h.Ledger.Balance(ctx, t.UserID); err != nil || bal < c.r.Rate {
				continue
			}
		}
		if !h.Engine.Take(t) {
			return // matched with a searcher, or cancelled, meanwhile
		}
		slog.Info("search found a receiver", "user", t.UserID, "receiver", c.r.UserID, "rate", c.r.Rate)
		if c.r.Rate == 0 {
			h.ringFromSearch(ctx, t, c.r.UserID, 0)
		} else {
			h.makeOffer(ctx, t, c.r.UserID, c.r.Rate)
		}
		return
	}
}

func (h *Handler) talkEnabled() bool {
	return h.Wallet != nil && h.Wallet.Cfg().Enabled && h.Wallet.Cfg().Talk.Enabled
}

// makeOffer asks searcher t whether to call "to" at rate per minute.
func (h *Handler) makeOffer(ctx context.Context, t *matching.Ticket, to string, rate int64) {
	them, err := h.Users.Public(ctx, to)
	if err != nil {
		h.backToSearch(t, to)
		return
	}
	f := &offer{id: newID(), t: t, to: to, rate: rate}
	f.timer = time.AfterFunc(OfferTimeout, func() {
		if h.offers.take(t.UserID, f.id) != nil {
			h.Hub.Send(t.UserID, map[string]any{"type": "match.offer_ended", "offer_id": f.id, "reason": "timeout"})
			h.backToSearch(t, to)
		}
	})
	h.offers.add(f)
	h.Hub.Send(t.UserID, map[string]any{"type": "match.offer", "offer_id": f.id, "peer": them, "rate_per_minute": rate})
}

// answerOffer: the searcher calls the person offered, or skips them.
func (h *Handler) answerOffer(ctx context.Context, uid, id string, accept bool) {
	f := h.offers.take(uid, id)
	if f == nil {
		h.Hub.Send(uid, map[string]any{"type": "match.offer_ended", "offer_id": id, "reason": "gone"})
		return
	}
	slog.Info("search offer answered", "user", uid, "receiver", f.to, "accept", accept)
	if accept {
		h.ringFromSearch(ctx, f.t, f.to, f.rate)
	} else {
		h.backToSearch(f.t, f.to)
	}
}

// ringFromSearch rings "to" for searcher t, at no more than maxRate (what
// they were shown). If it can't ring, t goes back to searching.
func (h *Handler) ringFromSearch(ctx context.Context, t *matching.Ticket, to string, maxRate int64) {
	p, code := h.prepareRing(ctx, t.UserID, to, false)
	if code == "" && p.g.rate > maxRate {
		code = "rate_changed"
	}
	if code == "" && !h.launchRing(p, t) {
		code = "ring_busy"
	}
	if code != "" {
		slog.Info("search ring not started", "user", t.UserID, "receiver", to, "code", code)
		h.backToSearch(t, to)
	}
}

// searchRingEnded: a ring Find someone started didn't become a call. Unless
// the searcher cancelled it (or left), they keep searching.
func (h *Handler) searchRingEnded(g *ring, reason string) {
	if reason == "cancelled" || !h.Hub.IsOnline(g.from) || h.Calls.InCall(g.from) {
		return
	}
	h.backToSearch(g.search, g.to)
}

// backToSearch puts searcher t back in the queue, never to be offered skip
// again this search.
func (h *Handler) backToSearch(t *matching.Ticket, skip string) {
	if t.Skip == nil {
		t.Skip = map[string]struct{}{}
	}
	t.Skip[skip] = struct{}{}
	if !h.Hub.IsOnline(t.UserID) {
		return
	}
	h.Hub.Send(t.UserID, map[string]any{"type": "match.searching"})
	h.Engine.Requeue(t)
}

// stopSearch ends whatever Find someone is doing for uid beyond the queue:
// an offer waiting for their answer, or a ring it started.
func (h *Handler) stopSearch(uid string) {
	h.offers.take(uid, "")
	h.rings.mu.Lock()
	g := h.rings.byUser[uid]
	h.rings.mu.Unlock()
	if g != nil && g.from == uid && g.search != nil {
		if g = h.rings.take(g.id, uid); g != nil {
			h.ringEnded(g, "cancelled")
		}
	}
}
