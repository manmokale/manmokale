//go:build e2e

package e2e

import (
	"testing"
	"time"
)

// Recently joined: public profiles, newest first; private ones stay out.
func TestNewPeople(t *testing.T) {
	viewer := login(t, "male", []string{"mr"}, 18.52, 73.85)
	hidden := login(t, "female", []string{"mr"}, 18.52, 73.85)
	setPublic(t, hidden, false)
	older := login(t, "female", []string{"mr"}, 18.52, 73.85)
	newer := login(t, "female", []string{"hi"}, 18.52, 73.85)
	for _, u := range []*user{older, newer} {
		if c := call(t, "PUT", "/v1/me/talk", u.token, map[string]any{"public_profile": true, "rate_per_minute": 0}, nil); c != 200 {
			t.Fatalf("go public: %d", c)
		}
	}
	var out struct {
		People []map[string]any `json:"people"`
	}
	if c := call(t, "GET", "/v1/people/new", viewer.token, nil, &out); c != 200 {
		t.Fatalf("people/new: %d", c)
	}
	pos := map[string]int{}
	var prev time.Time
	for i, p := range out.People {
		pos[p["id"].(string)] = i + 1
		at, err := time.Parse(time.RFC3339Nano, p["joined_at"].(string))
		if err != nil {
			t.Fatalf("joined_at: %v", p["joined_at"])
		}
		if i > 0 && at.After(prev) {
			t.Fatalf("not newest first at %d", i)
		}
		prev = at
	}
	if pos[hidden.id] != 0 {
		t.Fatal("private profile listed")
	}
	if pos[viewer.id] != 0 {
		t.Fatal("listed myself")
	}
	if pos[newer.id] == 0 || pos[older.id] == 0 || pos[newer.id] > pos[older.id] {
		t.Fatalf("want newer before older: %v", pos)
	}
}
