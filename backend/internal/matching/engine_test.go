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

func TestRadiusWidensWithWait(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	_ = e.Enqueue(tk("pune", Male, Any, &pune, "mr"))
	_ = e.Enqueue(tk("mumbai", Female, Any, &mumbai, "mr"))
	if len(*m) != 0 {
		t.Fatalf("120km apart should not match at 25km radius")
	}
	c.add(11 * time.Second) // both radii now 500km
	e.Tick()
	if len(*m) != 1 {
		t.Fatalf("expected match after radius widened")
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

func TestUnknownLocationWaitsForAnywhere(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	_ = e.Enqueue(tk("noloc", Male, Any, nil, "en"))
	_ = e.Enqueue(tk("x", Female, Any, &pune, "en"))
	if len(*m) != 0 {
		t.Fatalf("no location should not match within a radius")
	}
	c.add(31 * time.Second)
	e.Tick()
	if len(*m) != 1 {
		t.Fatalf("expected match once radius is unlimited")
	}
}

func TestPrefersCloserAndSameLanguage(t *testing.T) {
	e, c, m, _ := newTestEngine(t)
	_ = e.Enqueue(tk("far", Female, Any, &mumbai, "mr"))
	c.add(time.Second)
	_ = e.Enqueue(tk("near", Female, Any, &pune2, "mr"))
	c.add(time.Second)
	_ = e.Enqueue(tk("me", Male, Female, &pune, "mr"))
	if len(*m) != 1 || (*m)[0].A.UserID != "near" {
		t.Fatalf("expected near, got %+v", *m)
	}
}

func TestBlockedAndRecentAreSkipped(t *testing.T) {
	e, _, m, _ := newTestEngine(t)
	a := tk("a", Male, Any, &pune, "en")
	a.Blocked = map[string]struct{}{"b": {}}
	_ = e.Enqueue(a)
	_ = e.Enqueue(tk("b", Female, Any, &pune, "en"))
	if len(*m) != 0 {
		t.Fatalf("blocked pair matched")
	}
	e.Cancel("a")
	e.Cancel("b")

	e.RecordPair("c", "d")
	_ = e.Enqueue(tk("c", Male, Any, &pune, "en"))
	_ = e.Enqueue(tk("d", Female, Any, &pune, "en"))
	if len(*m) != 0 {
		t.Fatalf("recent pair matched")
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
