package matching

import (
	"context"
	"errors"
	"math"
	"sort"
	"sync"
	"time"
)

var ErrInvalidTicket = errors.New("invalid ticket")

type Engine struct {
	cfg Config
	now func() time.Time

	mu      sync.Mutex
	waiting map[string]*Ticket
	recent  map[string][]string // userID -> last N peers, newest last

	onMatch   func(Match)
	onTimeout func(userID string)
}

func NewEngine(cfg Config, onMatch func(Match), onTimeout func(string)) *Engine {
	if cfg.TickInterval <= 0 {
		cfg.TickInterval = 2 * time.Second
	}
	if len(cfg.RadiusSteps) == 0 {
		cfg.RadiusSteps = []RadiusStep{{After: 0, Km: 0}}
	}
	sort.Slice(cfg.RadiusSteps, func(i, j int) bool { return cfg.RadiusSteps[i].After < cfg.RadiusSteps[j].After })
	return &Engine{
		cfg:       cfg,
		now:       time.Now,
		waiting:   map[string]*Ticket{},
		recent:    map[string][]string{},
		onMatch:   onMatch,
		onTimeout: onTimeout,
	}
}

// Enqueue adds (or replaces) a user's ticket and tries to match it immediately.
func (e *Engine) Enqueue(t *Ticket) error {
	if t.UserID == "" || !t.Gender.Valid() || !t.Want.ValidWant() || len(t.Languages) == 0 {
		return ErrInvalidTicket
	}
	t.EnqueuedAt = e.now()
	e.mu.Lock()
	e.waiting[t.UserID] = t
	m, ok := e.matchLocked(t)
	e.mu.Unlock()
	if ok {
		e.onMatch(m)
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
	n := e.cfg.RecentPeerWindow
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
	t := time.NewTicker(e.cfg.TickInterval)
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
		if e.cfg.MaxWait > 0 && now.Sub(t.EnqueuedAt) >= e.cfg.MaxWait {
			delete(e.waiting, t.UserID)
			expired = append(expired, t.UserID)
			continue
		}
		if m, ok := e.matchLocked(t); ok {
			matches = append(matches, m)
		}
	}
	e.mu.Unlock()

	for _, m := range matches {
		e.onMatch(m)
	}
	if e.onTimeout != nil {
		for _, u := range expired {
			e.onTimeout(u)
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
	g := e.cfg.RecentPeerGrace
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
	r := e.cfg.RadiusSteps[0].Km
	for _, s := range e.cfg.RadiusSteps {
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
