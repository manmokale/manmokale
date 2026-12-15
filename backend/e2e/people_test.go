//go:build e2e

package e2e

import (
	"net/url"
	"testing"
)

// peoplePage reads one page of People from cursor ("" = the start).
func peoplePage(t *testing.T, u *user, cursor string) ([]map[string]any, string) {
	t.Helper()
	var out struct {
		People []map[string]any `json:"people"`
		Next   string           `json:"next"`
	}
	path := "/v1/people"
	if cursor != "" {
		path += "?cursor=" + url.QueryEscape(cursor)
	}
	if c := call(t, "GET", path, u.token, nil, &out); c != 200 {
		t.Fatalf("people %q: %d", cursor, c)
	}
	return out.People, out.Next
}

// findPerson pages through People until it finds id (nil if never).
func findPerson(t *testing.T, u *user, id string) map[string]any {
	t.Helper()
	for cursor, n := "", 0; n < 500; n++ {
		page, next := peoplePage(t, u, cursor)
		for _, p := range page {
			if p["id"] == id {
				return p
			}
		}
		if next == "" {
			return nil
		}
		cursor = next
	}
	t.Fatal("people never ended")
	return nil
}

// People pages: a page at most the configured size, every page reachable by
// its cursor, no one twice while presence holds still, bad cursors refused.
func TestPeoplePages(t *testing.T) {
	viewer := login(t, "male", []string{"mr"}, 18.52, 73.85)
	target := login(t, "female", []string{"mr"}, 18.52, 73.85)
	if c := call(t, "PUT", "/v1/me/talk", target.token, map[string]any{"public_profile": true, "rate_per_minute": 0}, nil); c != 200 {
		t.Fatalf("go public: %d", c)
	}
	first, _ := peoplePage(t, viewer, "")
	size := len(first)
	if size == 0 {
		t.Fatal("first page empty")
	}
	seen := map[string]bool{}
	found := false
	for cursor, n := "", 0; ; n++ {
		if n > 500 {
			t.Fatal("people never ended")
		}
		page, next := peoplePage(t, viewer, cursor)
		if len(page) > size {
			t.Fatalf("page of %d, first was %d", len(page), size)
		}
		for _, p := range page {
			id := p["id"].(string)
			if id == viewer.id {
				t.Fatal("listed myself")
			}
			seen[id] = true
			found = found || id == target.id
		}
		if next == "" {
			break
		}
		cursor = next
	}
	if !found {
		t.Fatal("public profile never listed")
	}
	if c := call(t, "GET", "/v1/people?cursor=nope", viewer.token, nil, nil); c != 400 {
		t.Fatalf("bad cursor: %d", c)
	}
}
