//go:build e2e

package e2e

import (
	"io"
	"math/rand"
	"net/http"
	"strings"
	"testing"
)

// A story with a price: viewers see it locked (a blurred preview, no link),
// pay once to open it, and the poster earns it minus the cut. Free stories
// stay as they were.
func TestPaidStories(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	owner := login(t, "female", []string{"mr"}, lat, lng)
	viewer := login(t, "male", []string{"mr"}, lat, lng)
	defer owner.ws.CloseNow()
	defer viewer.ws.CloseNow()
	setPublic(t, owner, true)

	if c, st := postStoryPriced(t, owner, "1234"); c == http.StatusServiceUnavailable {
		t.Skip("storage not configured on this server")
	} else if c != http.StatusBadRequest || st["error"] != "bad_price" {
		t.Fatalf("odd price: %d %v", c, st)
	}

	const price = 2000
	c, st := postStoryPriced(t, owner, "2000")
	if c != http.StatusCreated || st["price"] != float64(price) || st["locked"] == true {
		t.Fatalf("post paid story: %d %v", c, st)
	}
	id := st["id"].(string)
	link, _ := st["url"].(string)
	if !strings.HasPrefix(link, "/v1/story-media/") {
		t.Fatalf("owner's link: %q", link)
	}
	fetch := func(link string) int {
		res, err := http.Get(base() + link)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		_, _ = io.Copy(io.Discard, res.Body)
		return res.StatusCode
	}
	if c := fetch(link); c != http.StatusOK {
		t.Fatalf("owner's link: %d", c)
	}
	if c := fetch("/v1/story-media/" + id + "?exp=9999999999&sig=forged"); c != http.StatusForbidden {
		t.Fatalf("forged link: %d", c)
	}
	// A free one alongside, to see both kinds in one list.
	if c, _ := postStory(t, owner); c != http.StatusCreated {
		t.Fatalf("free story: %d", c)
	}

	// The viewer sees it locked: price and preview, no address.
	var p profileResp
	if c := call(t, "GET", "/v1/users/"+owner.id+"/profile", viewer.token, nil, &p); c != 200 || len(p.Stories) != 2 {
		t.Fatalf("profile: %d %v", c, p.Stories)
	}
	locked := p.Stories[0]
	if locked["locked"] != true || locked["url"] != nil || locked["price"] != float64(price) {
		t.Fatalf("viewer's paid story: %v", locked)
	}
	if pv, _ := locked["preview"].(string); !strings.HasPrefix(pv, "data:image/jpeg;base64,") {
		t.Fatalf("no preview: %v", locked)
	}
	if free := p.Stories[1]; free["locked"] == true || free["url"] == nil || free["price"] != nil {
		t.Fatalf("viewer's free story: %v", free)
	}

	unlock := func(u *user) (int, map[string]any) {
		var out map[string]any
		return call(t, "POST", "/v1/stories/"+id+"/unlock", u.token, nil, &out), out
	}
	if c, _ := unlock(owner); c != http.StatusBadRequest {
		t.Fatalf("owner unlocking: %d", c)
	}
	if c, out := unlock(viewer); c != http.StatusPaymentRequired {
		t.Fatalf("unlock without money: %d %v", c, out)
	}
	topup(t, viewer, 10000)
	before, ownerBefore := balance(t, viewer), earnings(t, owner)
	c, out := unlock(viewer)
	if c != http.StatusOK || out["balance"] != float64(before-price) {
		t.Fatalf("unlock: %d %v", c, out)
	}
	opened := out["story"].(map[string]any)
	if opened["locked"] == true || opened["unlocked"] != true || opened["preview"] != nil {
		t.Fatalf("opened story: %v", opened)
	}
	if c := fetch(opened["url"].(string)); c != http.StatusOK {
		t.Fatalf("viewer's link: %d", c)
	}
	if ev := owner.expect(t, "story.unlocked"); ev["story_id"] != id || ev["net"] != float64(price*7/10) {
		t.Fatalf("unlock event: %v", ev)
	}
	if e := earnings(t, owner); e != ownerBefore+price*7/10 {
		t.Fatalf("owner earnings %d, want %d", e, ownerBefore+price*7/10)
	}
	// Paying again charges nothing; the profile now shows it open.
	if c, out := unlock(viewer); c != http.StatusOK || out["balance"] != nil {
		t.Fatalf("second unlock: %d %v", c, out)
	}
	if b := balance(t, viewer); b != before-price {
		t.Fatalf("charged twice: %d", b)
	}
	call(t, "GET", "/v1/users/"+owner.id+"/profile", viewer.token, nil, &p)
	if s := p.Stories[0]; s["unlocked"] != true || s["url"] == nil {
		t.Fatalf("viewer's profile after paying: %v", s)
	}
	// The owner sees who paid and what it earned.
	var mine struct {
		Stories []map[string]any `json:"stories"`
	}
	call(t, "GET", "/v1/me/stories", owner.token, nil, &mine)
	if s := mine.Stories[0]; s["buyers"] != float64(1) || s["earned"] != float64(price*7/10) {
		t.Fatalf("owner's view: %v", s)
	}
}
