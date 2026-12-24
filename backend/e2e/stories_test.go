//go:build e2e

package e2e

import (
	"bytes"
	"encoding/json"
	"image"
	"image/png"
	"math/rand"
	"mime/multipart"
	"net/http"
	"testing"
)

// postStory uploads a small PNG as a free story of u.
func postStory(t *testing.T, u *user) (int, map[string]any) {
	t.Helper()
	return postStoryPriced(t, u, "")
}

// postStoryPriced uploads a small PNG as a story of u with a price ("" = none sent).
func postStoryPriced(t *testing.T, u *user, price string) (int, map[string]any) {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 18, 32))
	for i := range img.Pix {
		img.Pix[i] = byte(rand.Intn(256))
	}
	var pic, body bytes.Buffer
	_ = png.Encode(&pic, img)
	w := multipart.NewWriter(&body)
	fw, _ := w.CreateFormFile("file", "story.png")
	fw.Write(pic.Bytes())
	if price != "" {
		_ = w.WriteField("price", price)
	}
	w.Close()
	req, _ := http.NewRequest("POST", base()+"/v1/me/stories", &body)
	req.Header.Set("Content-Type", w.FormDataContentType())
	req.Header.Set("Authorization", "Bearer "+u.token)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	var out map[string]any
	_ = json.NewDecoder(res.Body).Decode(&out)
	return res.StatusCode, out
}

type profileResp struct {
	Profile map[string]any   `json:"profile"`
	Stories []map[string]any `json:"stories"`
}

// Stories on a profile: who can see them (public: anyone; private: friends),
// the unseen ring, view counts for the owner, and deleting.
func TestStories(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	owner := login(t, "female", []string{"mr"}, lat, lng)
	setPublic(t, owner, false)
	friend := login(t, "male", []string{"mr"}, lat, lng)
	stranger := login(t, "male", []string{"mr"}, lat, lng)
	defer owner.ws.CloseNow()
	defer friend.ws.CloseNow()
	defer stranger.ws.CloseNow()

	code, st := postStory(t, owner)
	if code == http.StatusServiceUnavailable {
		t.Skip("storage not configured on this server")
	}
	if code != 201 || st["id"] == "" || st["url"] == "" {
		t.Fatalf("post story: %d %v", code, st)
	}
	storyID := st["id"].(string)
	if res, err := http.Get(st["url"].(string)); err != nil || res.StatusCode != 200 {
		t.Fatalf("story photo not readable: %v %v", err, res)
	}

	// Private profile: only friends see it.
	if c := call(t, "GET", "/v1/users/"+owner.id+"/profile", stranger.token, nil, nil); c != 403 {
		t.Fatalf("stranger saw a private profile: %d", c)
	}
	if c := call(t, "POST", "/v1/stories/"+storyID+"/seen", stranger.token, nil, nil); c != 404 {
		t.Fatalf("stranger marked a private story seen: %d", c)
	}
	befriend(t, friend, owner)
	var p profileResp
	if c := call(t, "GET", "/v1/users/"+owner.id+"/profile", friend.token, nil, &p); c != 200 {
		t.Fatalf("friend profile: %d", c)
	}
	if p.Profile["friend"] != true || num(p.Profile, "stories") != 1 || p.Profile["unseen_stories"] != true ||
		len(p.Stories) != 1 || p.Stories[0]["seen"] != false || p.Stories[0]["views"] != nil {
		t.Fatalf("friend view: %+v", p)
	}

	// Seen: the ring goes, the owner sees one view.
	if c := call(t, "POST", "/v1/stories/"+storyID+"/seen", friend.token, nil, nil); c != 204 {
		t.Fatalf("seen: %d", c)
	}
	call(t, "GET", "/v1/users/"+owner.id+"/profile", friend.token, nil, &p)
	if p.Profile["unseen_stories"] != false || p.Stories[0]["seen"] != true {
		t.Fatalf("after seen: %+v", p)
	}
	var mine struct {
		Stories []map[string]any `json:"stories"`
	}
	call(t, "GET", "/v1/me/stories", owner.token, nil, &mine)
	if len(mine.Stories) != 1 || num(mine.Stories[0], "views") != 1 {
		t.Fatalf("mine: %+v", mine)
	}

	// Public: strangers see it too, and it shows on People with its stories.
	call(t, "PUT", "/v1/me/talk", owner.token, map[string]any{"public_profile": true, "rate_per_minute": 0}, nil)
	if c := call(t, "GET", "/v1/users/"+owner.id+"/profile", stranger.token, nil, &p); c != 200 || len(p.Stories) != 1 {
		t.Fatalf("stranger, public profile: %d %+v", c, p)
	}
	x := findPerson(t, stranger, owner.id)
	if x == nil || num(x, "stories") != 1 || x["unseen_stories"] != true {
		t.Fatal("public profile's stories not on People")
	}

	// Only the owner deletes.
	if c := call(t, "DELETE", "/v1/me/stories/"+storyID, stranger.token, nil, nil); c != 404 {
		t.Fatalf("someone else deleted a story: %d", c)
	}
	if c := call(t, "DELETE", "/v1/me/stories/"+storyID, owner.token, nil, nil); c != 204 {
		t.Fatalf("delete: %d", c)
	}
	call(t, "GET", "/v1/users/"+owner.id+"/profile", stranger.token, nil, &p)
	if len(p.Stories) != 0 {
		t.Fatalf("deleted story still shown: %+v", p.Stories)
	}
}
