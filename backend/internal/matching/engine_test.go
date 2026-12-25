package matching

import (
	"testing"
	"time"
)

type clock struct{ t time.Time }

func (c *clock) now() time.Time      { return c.t }
func (c *clock) add(d time.Duration) { c.t = c.t.Add(d) }
func f(v float64) *float64           { return &v }

func newTestEngine(t *testing.T) (*Engine, *clock, *[]Match, *[]string) {
	t.Helper()
	var matches []Match
	var timeouts []string
	c := &clock{t: time.Unix(1_700_000_000, 0)}
	e := NewEngine(Config{
		MaxWait:          60 * time.Second,
		RecentPeerWindow: 3,
		RecentPeerGrace:  15 * time.Second,
		RadiusSteps: []RadiusStep{
			{After: 0, Km: 25},
			{After: 10 * time.Second, Km: 500},
			{After: 30 * time.Second, Km: 0},
		},
	}, func(m Match) { matches = append(matches, m) }, func(u string) { timeouts = append(timeouts, u) })
	e.now = c.now
	return e, c, &matches, &timeouts
}

// Pune and Mumbai are ~120 km apart; Delhi ~1150 km from Pune.
var (
	pune   = [2]float64{18.52, 73.86}
	pune2  = [2]float64{18.55, 73.80}
	mumbai = [2]float64{19.08, 72.88}
	delhi  = [2]float64{28.61, 77.21}
)

func tk(id string, g, want Gender, loc *[2]float64, langs ...string) *Ticket {
	t := &Ticket{UserID: id, Gender: g, Want: want, Languages: langs}
	if loc != nil {
		t.Lat, t.Lng = f(loc[0]), f(loc[1])
	}
	return t
}

func TestGenderPreferenceMustBeMutual(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	_ = e.Enqueue(tk("boy", Male, Female, &pune, "mr"))
	c.add(time.Second)
	_ = e.Enqueue(tk("girl-wants-girls", Female, Female, &pune, "mr"))
	if len(*m) != 0 {
		t.Fatalf("expected no match, got %v", *m)
	}
	_ = e.Enqueue(tk("girl", Female, Male, &pune, "mr"))
	if len(*m) != 1 || (*m)[0].A.UserID != "boy" || (*m)[0].B.UserID != "girl" {
		t.Fatalf("expected boy<->girl, got %+v", *m)
	}
}

func TestAnyMatchesEveryone(t *testing.T) {
	e, _, m, _ := newTestEngine(t)
	_ = e.Enqueue(tk("a", Other, Any, &pune, "en"))
	_ = e.Enqueue(tk("b", Male, Any, &pune, "en"))
	if len(*m) != 1 {
		t.Fatalf("expected match")
	}
}

func TestNeedsCommonLanguage(t *testing.T) {
	e, _, m, _ := newTestEngine(t)
	_ = e.Enqueue(tk("a", Male, Any, &pune, "mr", "hi"))
	_ = e.Enqueue(tk("b", Female, Any, &pune, "ta"))
	if len(*m) != 0 {
		t.Fatalf("expected no match")
	}
	_ = e.Enqueue(tk("c", Female, Any, &pune, "en", "hi"))
	if len(*m) != 1 || (*m)[0].CommonLanguages[0] != "hi" {
		t.Fatalf("expected match on hi, got %+v", *m)
	}
}

func TestNearbyRadiusWidensWithWait(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	a := tk("pune", Male, Any, &pune, "mr")
	a.MaxDistanceKm = 500
	b := tk("mumbai", Female, Any, &mumbai, "mr")
	b.MaxDistanceKm = 500
	_ = e.Enqueue(a)
	_ = e.Enqueue(b)
	if len(*m) != 0 {
		t.Fatalf("120km apart should not match at 25km radius")
	}
	c.add(5 * time.Second) // still 25km
	e.Tick()
	if len(*m) != 0 {
		t.Fatalf("should not match before the radius widens")
	}
	c.add(6 * time.Second) // 11s: test steps widen to 500km
	e.Tick()
	if len(*m) != 1 {
		t.Fatalf("expected match after radius widened")
	}
}

func TestAnywhereMatchesImmediatelyAtAnyDistance(t *testing.T) {
	e, _, m, _ := newTestEngine(t)
	_ = e.Enqueue(tk("pune", Male, Any, &pune, "hi"))
	_ = e.Enqueue(tk("delhi", Female, Any, &delhi, "hi"))
	if len(*m) != 1 {
		t.Fatalf("anywhere searches should match right away, 1150km apart")
	}
}

func TestUserMaxDistanceCapsRadius(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	a := tk("pune", Male, Any, &pune, "hi")
	a.MaxDistanceKm = 50
	_ = e.Enqueue(a)
	_ = e.Enqueue(tk("delhi", Female, Any, &delhi, "hi"))
	c.add(40 * time.Second) // engine radius is unlimited now, but pune caps at 50
	e.Tick()
	if len(*m) != 0 {
		t.Fatalf("user cap should prevent match")
	}
}

func TestUnknownLocation(t *testing.T) {
	e, _, m, _ := newTestEngine(t)
	near := tk("nearby-only", Female, Any, &pune, "en")
	near.MaxDistanceKm = 50
	_ = e.Enqueue(near)
	_ = e.Enqueue(tk("noloc", Male, Any, nil, "en"))
	if len(*m) != 0 {
		t.Fatalf("no location can't satisfy a Nearby search")
	}
	_ = e.Enqueue(tk("anywhere", Female, Any, &pune, "en"))
	if len(*m) != 1 || (*m)[0].B.UserID != "anywhere" && (*m)[0].A.UserID != "anywhere" {
		t.Fatalf("no location should match an Anywhere search immediately, got %+v", *m)
	}
}

func TestPrefersCloserAndSameLanguage(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	_ = e.Enqueue(tk("far", Female, Male, &mumbai, "mr"))
	c.add(time.Second)
	_ = e.Enqueue(tk("near", Female, Male, &pune2, "mr"))
	c.add(time.Second)
	_ = e.Enqueue(tk("me", Male, Female, &pune, "mr"))
	if len(*m) != 1 || (*m)[0].A.UserID != "near" {
		t.Fatalf("expected near, got %+v", *m)
	}
}

func TestBlockedIsNeverMatched(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	a := tk("a", Male, Any, &pune, "en")
	a.Blocked = map[string]struct{}{"b": {}}
	_ = e.Enqueue(a)
	_ = e.Enqueue(tk("b", Female, Any, &pune, "en"))
	c.add(50 * time.Second)
	e.Tick()
	if len(*m) != 0 {
		t.Fatalf("blocked pair matched")
	}
}

func TestRecentPartnerOnlyAfterGrace(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	e.RecordPair("c", "d")
	_ = e.Enqueue(tk("c", Male, Any, &pune, "en"))
	_ = e.Enqueue(tk("d", Female, Any, &pune, "en"))
	if len(*m) != 0 {
		t.Fatalf("recent pair matched immediately")
	}
	c.add(10 * time.Second)
	e.Tick()
	if len(*m) != 0 {
		t.Fatalf("recent pair matched before grace")
	}
	c.add(6 * time.Second)
	e.Tick()
	if len(*m) != 1 {
		t.Fatalf("recent pair should match after grace when nobody else is around")
	}
}

func TestRecentPartnerMatchesAtOnceWithoutGrace(t *testing.T) {
	e, _, m, _ := newTestEngine(t)
	c := *e.cfg.Get()
	c.RecentPeerGrace = 0
	e.SetConfig(c)
	e.RecordPair("c", "d")
	_ = e.Enqueue(tk("c", Male, Any, &pune, "en"))
	_ = e.Enqueue(tk("d", Female, Any, &pune, "en"))
	if len(*m) != 1 {
		t.Fatalf("with no grace a recent partner should match when nobody else is waiting")
	}
}

func TestFreshPersonBeatsRecentPartner(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	e.RecordPair("c", "d")
	_ = e.Enqueue(tk("c", Male, Female, &pune, "en"))
	_ = e.Enqueue(tk("d", Female, Male, &pune, "en"))
	c.add(20 * time.Second) // grace over for c and d
	_ = e.Enqueue(tk("fresh", Female, Male, &mumbai, "en"))
	if len(*m) != 1 {
		t.Fatalf("expected one match, got %d", len(*m))
	}
	got := (*m)[0]
	if !(got.A.UserID == "c" && got.B.UserID == "fresh") {
		t.Fatalf("fresh person should win over a recent partner, got %s<->%s", got.A.UserID, got.B.UserID)
	}
}

func TestTimeoutAndCancel(t *testing.T) {
	e, c, _, timeouts := newTestEngine(t)
	_ = e.Enqueue(tk("lonely", Male, Female, &pune, "en"))
	_ = e.Enqueue(tk("quitter", Male, Female, &pune, "en"))
	if !e.Cancel("quitter") || e.IsWaiting("quitter") {
		t.Fatalf("cancel failed")
	}
	c.add(61 * time.Second)
	e.Tick()
	if len(*timeouts) != 1 || (*timeouts)[0] != "lonely" || e.WaitingCount() != 0 {
		t.Fatalf("expected lonely to time out, got %v", *timeouts)
	}
}

func TestInvalidTicket(t *testing.T) {
	e, _, _, _ := newTestEngine(t)
	if err := e.Enqueue(tk("a", Any, Female, nil, "en")); err != ErrInvalidTicket {
		t.Fatalf("gender any should be invalid, got %v", err)
	}
	if err := e.Enqueue(tk("a", Male, Female, nil)); err != ErrInvalidTicket {
		t.Fatalf("no languages should be invalid")
	}
}

// A searcher with nobody to pair with goes to the fallback; a searcher who
// can be paired never does.
func TestFallbackOnlyWhenNoSearcherFits(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	var fell []string
	e.SetFallback(func(t *Ticket) { fell = append(fell, t.UserID) })
	_ = e.Enqueue(tk("boy", Male, Female, &pune, "mr"))
	if len(fell) != 1 || fell[0] != "boy" {
		t.Fatalf("fallback on enqueue: %v", fell)
	}
	c.add(time.Second)
	_ = e.Enqueue(tk("girl", Female, Male, &pune, "mr"))
	if len(*m) != 1 || len(fell) != 1 {
		t.Fatalf("searchers first: matches %v, fallbacks %v", *m, fell)
	}
	_ = e.Enqueue(tk("lonely", Male, Female, &pune, "mr"))
	e.Tick()
	if len(fell) != 3 || fell[2] != "lonely" {
		t.Fatalf("fallback on tick: %v", fell)
	}
}

// Take holds a ticket out of the queue; Requeue puts it back with its
// original start, matches it, or times it out.
func TestTakeAndRequeue(t *testing.T) {
	e, c, m, timeouts := newTestEngine(t)
	boy := tk("boy", Male, Female, &pune, "mr")
	_ = e.Enqueue(boy)
	start := boy.EnqueuedAt
	if !e.Take(boy) || e.IsWaiting("boy") || e.Take(boy) {
		t.Fatal("take")
	}
	// While held, a searcher who'd fit isn't matched with him.
	c.add(time.Second)
	_ = e.Enqueue(tk("girl", Female, Male, &pune, "mr"))
	if len(*m) != 0 {
		t.Fatalf("matched while held: %v", *m)
	}
	e.Requeue(boy)
	if len(*m) != 1 || boy.EnqueuedAt != start {
		t.Fatalf("requeue: %v, enqueued %v want %v", *m, boy.EnqueuedAt, start)
	}

	late := tk("late", Male, Female, &pune, "mr")
	_ = e.Enqueue(late)
	e.Take(late)
	c.add(61 * time.Second)
	e.Requeue(late)
	if e.IsWaiting("late") || len(*timeouts) != 1 {
		t.Fatalf("requeue past MaxWait: waiting %v timeouts %v", e.IsWaiting("late"), *timeouts)
	}

	// A new search meanwhile wins over the old ticket.
	old := tk("again", Male, Female, &pune, "mr")
	_ = e.Enqueue(old)
	e.Take(old)
	fresh := tk("again", Male, Female, &pune, "hi")
	_ = e.Enqueue(fresh)
	e.Requeue(old)
	if e.Take(old) || !e.Take(fresh) {
		t.Fatal("old ticket replaced the new one")
	}
}

func TestReceiverFit(t *testing.T) {
	e, _, _, _ := newTestEngine(t)
	boy := tk("boy", Male, Female, &pune, "mr", "hi")
	boy.MaxDistanceKm = 50
	_ = e.Enqueue(boy)
	r := func(id string, g Gender, loc [2]float64, rate int64, langs ...string) Receiver {
		return Receiver{UserID: id, Gender: g, Languages: langs, Lat: f(loc[0]), Lng: f(loc[1]), Rate: rate}
	}
	if _, ok := e.ReceiverFit(boy, r("m", Male, pune, 0, "mr")); ok {
		t.Error("wrong gender fits")
	}
	if _, ok := e.ReceiverFit(boy, r("ta", Female, pune, 0, "ta")); ok {
		t.Error("no common language fits")
	}
	if _, ok := e.ReceiverFit(boy, r("far", Female, delhi, 0, "mr")); ok {
		t.Error("beyond the radius fits")
	}
	free, ok1 := e.ReceiverFit(boy, r("free", Female, pune2, 0, "hi"))
	paid, ok2 := e.ReceiverFit(boy, r("paid", Female, pune, 1000, "mr"))
	if !ok1 || !ok2 || free <= paid {
		t.Errorf("free %v (%v) should rank above paid %v (%v)", free, ok1, paid, ok2)
	}
	boy.Skip = map[string]struct{}{"free": {}}
	if _, ok := e.ReceiverFit(boy, r("free", Female, pune2, 0, "hi")); ok {
		t.Error("skipped receiver fits")
	}
	boy.Blocked = map[string]struct{}{"paid": {}}
	if _, ok := e.ReceiverFit(boy, r("paid", Female, pune, 1000, "mr")); ok {
		t.Error("blocked receiver fits")
	}
	e.RecordPair("boy", "recent")
	if _, ok := e.ReceiverFit(boy, r("recent", Female, pune, 0, "mr")); ok {
		t.Error("recent partner fits")
	}
}
