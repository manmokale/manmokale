package matching

import (
	"context"
	"errors"
	"github.com/pavanyewale/manmokale/backend/internal/live"
	"math"
	"sort"
	"sync"
	"time"
)

var ErrInvalidTicket = errors.New("invalid ticket")

type Engine struct {
	cfg *live.Value[Config]
	now func() time.Time

	mu      sync.Mutex
	waiting map[string]*Ticket
	recent  map[string][]string // userID -> last N peers, newest last

	onMatch   func(Match)
	onTimeout func(userID string)
	// Called (outside the lock) for a ticket no other searcher matched, to
	// try someone ready to receive calls instead. See SetFallback.
	fallback func(*Ticket)
}

// SetFallback sets f to run whenever a waiting ticket finds no searcher:
// on Enqueue and on every tick. Searchers are always tried first. f runs
// outside the engine's lock and may Take the ticket.
func (e *Engine) SetFallback(f func(*Ticket)) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.fallback = f
}

// Take removes t from the queue if it is still waiting there (not matched
// or replaced meanwhile), for the fallback to offer it to someone. Put it
// back with Requeue if that doesn't work out.
func (e *Engine) Take(t *Ticket) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.waiting[t.UserID] != t {
		return false
	}
	delete(e.waiting, t.UserID)
	return true
}

// Requeue puts a taken ticket back, keeping when it was first enqueued (so
// MaxWait counts the whole search), unless the user started a new search
// meanwhile. It is matched at once if it can be.
func (e *Engine) Requeue(t *Ticket) {
	e.mu.Lock()
	if _, newer := e.waiting[t.UserID]; newer {
		e.mu.Unlock()
		return
	}
	if e.cfg.Get().MaxWait > 0 && e.now().Sub(t.EnqueuedAt) >= e.cfg.Get().MaxWait {
		e.mu.Unlock()
		if e.onTimeout != nil {
			e.onTimeout(t.UserID)
		}
		return
	}
	e.waiting[t.UserID] = t
	m, ok := e.matchLocked(t)
	fb := e.fallback
	e.mu.Unlock()
	if ok {
		e.onMatch(m)
	} else if fb != nil {
		fb(t)
	}
}

// RecentlyPaired reports whether a and b talked lately.
func (e *Engine) RecentlyPaired(a, b string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.recentlyPaired(a, b)
}

// Radius is t's current search radius in km (0 = no limit).
func (e *Engine) Radius(t *Ticket) float64 { return e.radius(t, e.now()) }

func NewEngine(cfg Config, onMatch func(Match), onTimeout func(string)) *Engine {
	return &Engine{
		cfg:       live.New(Normalize(cfg)),
		now:       time.Now,
		waiting:   map[string]*Ticket{},
		recent:    map[string][]string{},
		onMatch:   onMatch,
		onTimeout: onTimeout,
	}
}

// Normalize fills defaults and sorts the radius steps.
func Normalize(cfg Config) Config {
	if cfg.TickInterval <= 0 {
		cfg.TickInterval = 2 * time.Second
	}
	cfg.RadiusSteps = append([]RadiusStep(nil), cfg.RadiusSteps...)
	if len(cfg.RadiusSteps) == 0 {
		cfg.RadiusSteps = []RadiusStep{{After: 0, Km: 0}}
	}
	sort.Slice(cfg.RadiusSteps, func(i, j int) bool { return cfg.RadiusSteps[i].After < cfg.RadiusSteps[j].After })
	return cfg
}

// SetConfig applies new settings from the next tick (the tick interval
// itself only after a restart).
func (e *Engine) SetConfig(cfg Config) { e.cfg.Set(Normalize(cfg)) }

// Enqueue adds (or replaces) a user's ticket and tries to match it immediately.
func (e *Engine) Enqueue(t *Ticket) error {
	if t.UserID == "" || !t.Gender.Valid() || !t.Want.ValidWant() || len(t.Languages) == 0 {
		return ErrInvalidTicket
	}
	t.EnqueuedAt = e.now()
	e.mu.Lock()
	e.waiting[t.UserID] = t
	m, ok := e.matchLocked(t)
	fb := e.fallback
	e.mu.Unlock()
	if ok {
		e.onMatch(m)
	} else if fb != nil {
		fb(t)
	}
	return nil
}

// Cancel removes a user from the queue. Returns false if they weren't waiting.
func (e *Engine) Cancel(userID string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	_, ok := e.waiting[userID]
	delete(e.waiting, userID)
	return ok
}

func (e *Engine) IsWaiting(userID string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	_, ok := e.waiting[userID]
	return ok
}

func (e *Engine) WaitingCount() int {
	e.mu.Lock()
	defer e.mu.Unlock()
	return len(e.waiting)
}

// RecordPair remembers that a and b talked, so they aren't re-matched right away.
func (e *Engine) RecordPair(a, b string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.pushRecent(a, b)
	e.pushRecent(b, a)
}

func (e *Engine) pushRecent(u, peer string) {
	n := e.cfg.Get().RecentPeerWindow
	if n <= 0 {
		return
	}
	l := append(e.recent[u], peer)
	if len(l) > n {
		l = l[len(l)-n:]
	}
	e.recent[u] = l
}

// Run re-tries matching on every tick, as radii widen with wait time, and
// expires tickets older than MaxWait.
func (e *Engine) Run(ctx context.Context) {
	t := time.NewTicker(e.cfg.Get().TickInterval)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			e.Tick()
		}
	}
}

func (e *Engine) Tick() {
	var matches []Match
	var expired []string
	var unmatched []*Ticket
	now := e.now()

	e.mu.Lock()
	// Oldest first, so the longest-waiting users get first pick.
	tickets := make([]*Ticket, 0, len(e.waiting))
	for _, t := range e.waiting {
		tickets = append(tickets, t)
	}
	sort.Slice(tickets, func(i, j int) bool { return tickets[i].EnqueuedAt.Before(tickets[j].EnqueuedAt) })
	for _, t := range tickets {
		if _, still := e.waiting[t.UserID]; !still {
			continue // matched earlier in this tick
		}
		if e.cfg.Get().MaxWait > 0 && now.Sub(t.EnqueuedAt) >= e.cfg.Get().MaxWait {
			delete(e.waiting, t.UserID)
			expired = append(expired, t.UserID)
			continue
		}
		if m, ok := e.matchLocked(t); ok {
			matches = append(matches, m)
		}
	}
	// Still waiting after every searcher had its pick.
	for _, t := range tickets {
		if e.waiting[t.UserID] == t {
			unmatched = append(unmatched, t)
		}
	}
	fb := e.fallback
	e.mu.Unlock()

	for _, m := range matches {
		e.onMatch(m)
	}
	if e.onTimeout != nil {
		for _, u := range expired {
			e.onTimeout(u)
		}
	}
	if fb != nil {
		for _, t := range unmatched {
			fb(t)
		}
	}
}

// matchLocked finds the best partner for t among waiting users. On success both
// are removed from the queue. Caller holds e.mu.
func (e *Engine) matchLocked(t *Ticket) (Match, bool) {
	now := e.now()
	var best *Ticket
	var bestCommon []string
	bestScore := math.Inf(-1)
	for _, c := range e.waiting {
		if c.UserID == t.UserID {
			continue
		}
		common, ok := e.compatible(t, c, now)
		if !ok {
			continue
		}
		s := score(t, c, common, now)
		if e.recentlyPaired(t.UserID, c.UserID) {
			s -= 1000 // only chosen when nobody fresh is compatible
		}
		if s > bestScore {
			best, bestCommon, bestScore = c, common, s
		}
	}
	if best == nil {
		return Match{}, false
	}
	delete(e.waiting, t.UserID)
	delete(e.waiting, best.UserID)
	// The one who waited longer is A (the caller who sends the WebRTC offer).
	if best.EnqueuedAt.Before(t.EnqueuedAt) {
		return Match{A: best, B: t, CommonLanguages: commonLanguages(best.Languages, t.Languages)}, true
	}
	return Match{A: t, B: best, CommonLanguages: bestCommon}, true
}

func (e *Engine) compatible(a, b *Ticket, now time.Time) ([]string, bool) {
	if !wants(a.Want, b.Gender) || !wants(b.Want, a.Gender) {
		return nil, false
	}
	if _, x := a.Blocked[b.UserID]; x {
		return nil, false
	}
	if _, x := b.Blocked[a.UserID]; x {
		return nil, false
	}
	if e.recentlyPaired(a.UserID, b.UserID) && !e.graceOver(a, b, now) {
		return nil, false
	}
	common := commonLanguages(a.Languages, b.Languages)
	if len(common) == 0 {
		return nil, false
	}
	limit := minRadius(e.radius(a, now), e.radius(b, now))
	if limit > 0 {
		d, known := distanceKm(a, b)
		// Without a location we can't honour a "Nearby" radius.
		if !known || d > limit {
			return nil, false
		}
	}
	return common, true
}

// graceOver: both have waited RecentPeerGrace, so a recent partner beats no match.
// A grace of 0 never holds a recent partner back: they are only ranked last.
func (e *Engine) graceOver(a, b *Ticket, now time.Time) bool {
	g := e.cfg.Get().RecentPeerGrace
	return g <= 0 || (now.Sub(a.EnqueuedAt) >= g && now.Sub(b.EnqueuedAt) >= g)
}

func (e *Engine) recentlyPaired(a, b string) bool {
	for _, p := range e.recent[a] {
		if p == b {
			return true
		}
	}
	return false
}

// radius is the ticket's current search radius in km (0 = no limit).
//
// "Anywhere" searches (MaxDistanceKm 0) have no limit from the first second:
// distance only ranks candidates (closer scores higher). "Nearby" searches
// start tight and widen with wait time (RadiusSteps), never past the
// user's own cap.
func (e *Engine) radius(t *Ticket, now time.Time) float64 {
	if t.MaxDistanceKm <= 0 {
		return 0
	}
	waited := now.Sub(t.EnqueuedAt)
	r := e.cfg.Get().RadiusSteps[0].Km
	for _, s := range e.cfg.Get().RadiusSteps {
		if waited >= s.After {
			r = s.Km
		}
	}
	return minRadius(r, t.MaxDistanceKm)
}

// minRadius returns the tighter of two radii where 0 means unlimited.
func minRadius(a, b float64) float64 {
	switch {
	case a == 0:
		return b
	case b == 0:
		return a
	default:
		return math.Min(a, b)
	}
}

func wants(want, g Gender) bool { return want == Any || want == g }

func commonLanguages(a, b []string) []string {
	set := make(map[string]struct{}, len(b))
	for _, l := range b {
		set[l] = struct{}{}
	}
	var out []string
	for _, l := range a {
		if _, ok := set[l]; ok {
			out = append(out, l)
		}
	}
	return out
}

// score ranks a compatible candidate c for t. Higher is better.
func score(t, c *Ticket, common []string, now time.Time) float64 {
	s := 10 * float64(len(common))
	if t.Languages[0] == c.Languages[0] {
		s += 20 // same preferred language
	}
	if d, ok := distanceKm(t, c); ok {
		s += 50 * math.Max(0, 1-d/1000) // closer is better, flat beyond 1000 km
	}
	s += math.Min(now.Sub(c.EnqueuedAt).Seconds(), 60) // fairness to long waiters
	return s
}

func distanceKm(a, b *Ticket) (float64, bool) {
	if a.Lat == nil || a.Lng == nil || b.Lat == nil || b.Lng == nil {
		return 0, false
	}
	return Haversine(*a.Lat, *a.Lng, *b.Lat, *b.Lng), true
}

func Haversine(lat1, lng1, lat2, lng2 float64) float64 {
	const r = 6371.0
	rad := math.Pi / 180
	dLat := (lat2 - lat1) * rad
	dLng := (lng2 - lng1) * rad
	h := math.Sin(dLat/2)*math.Sin(dLat/2) + math.Cos(lat1*rad)*math.Cos(lat2*rad)*math.Sin(dLng/2)*math.Sin(dLng/2)
	return 2 * r * math.Asin(math.Sqrt(h))
}

// Receiver is someone ready to receive calls (public profile, taking calls,
// online and free) whom a searcher may be offered when no searcher fits.
type Receiver struct {
	UserID    string
	Gender    Gender
	Languages []string
	Lat, Lng  *float64
	Rate      int64 // per minute; 0 = free
}

// ReceiverFit says whether r suits searcher t, and how well (higher is
// better). The searcher's preferences decide: r takes calls from anyone.
// Free receivers rank above paid ones; then language and distance.
func (e *Engine) ReceiverFit(t *Ticket, r Receiver) (float64, bool) {
	if r.UserID == t.UserID || !wants(t.Want, r.Gender) || len(r.Languages) == 0 {
		return 0, false
	}
	if _, x := t.Blocked[r.UserID]; x {
		return 0, false
	}
	if _, x := t.Skip[r.UserID]; x {
		return 0, false
	}
	if e.RecentlyPaired(t.UserID, r.UserID) {
		return 0, false
	}
	common := commonLanguages(t.Languages, r.Languages)
	if len(common) == 0 {
		return 0, false
	}
	c := &Ticket{UserID: r.UserID, Languages: r.Languages, Lat: r.Lat, Lng: r.Lng}
	if limit := e.Radius(t); limit > 0 {
		d, known := distanceKm(t, c)
		if !known || d > limit {
			return 0, false
		}
	}
	c.EnqueuedAt = e.now() // no wait-time bonus: receivers aren't queued
	s := score(t, c, common, e.now())
	if r.Rate == 0 {
		s += 1000
	}
	return s, true
}
