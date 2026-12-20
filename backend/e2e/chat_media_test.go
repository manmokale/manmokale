//go:build e2e

package e2e

import (
	"bytes"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"io"
	"math/rand"
	"mime/multipart"
	"net/http"
	"strings"
	"testing"
)

// sendMedia uploads data as a chat photo, video or voice note from u to friend.
func sendMedia(t *testing.T, u *user, friend, kind string, data []byte, fields map[string]string) (int, map[string]any) {
	t.Helper()
	var body bytes.Buffer
	w := multipart.NewWriter(&body)
	_ = w.WriteField("kind", kind)
	for k, v := range fields {
		_ = w.WriteField(k, v)
	}
	fw, _ := w.CreateFormFile("file", "upload")
	fw.Write(data)
	w.Close()
	req, _ := http.NewRequest("POST", base()+"/v1/chats/"+friend+"/media", &body)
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

// Photos, videos and voice notes in a friend chat: delivered live, in the
// history with a working URL, checked by type, and only between friends.
func TestChatMedia(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	boy := login(t, "male", []string{"mr"}, lat, lng)
	girl := login(t, "female", []string{"mr"}, lat, lng)
	stranger := login(t, "male", []string{"mr"}, lat, lng)
	defer boy.ws.CloseNow()
	defer girl.ws.CloseNow()
	defer stranger.ws.CloseNow()

	img := image.NewRGBA(image.Rect(0, 0, 30, 20))
	for i := range img.Pix {
		img.Pix[i] = byte(rand.Intn(256))
	}
	var pic bytes.Buffer
	_ = png.Encode(&pic, img)

	// Not friends yet: refused before anything is stored.
	if code, _ := sendMedia(t, boy, girl.id, "image", pic.Bytes(), nil); code == http.StatusServiceUnavailable {
		t.Skip("storage not configured on this server")
	} else if code != http.StatusForbidden {
		t.Fatalf("media to a non-friend: want 403, got %d", code)
	}

	befriend(t, boy, girl)

	// A photo: stored, delivered, and fetchable at its URL.
	code, m := sendMedia(t, boy, girl.id, "image", pic.Bytes(), map[string]string{"width": "30", "height": "20"})
	if code != http.StatusCreated {
		t.Fatalf("send photo: %d %v", code, m)
	}
	media, _ := m["media"].(map[string]any)
	if media["kind"] != "image" || media["content_type"] != "image/png" || media["width"] != float64(30) {
		t.Fatalf("photo media: %v", media)
	}
	got := girl.expect(t, "chat.message")["message"].(map[string]any)
	if got["id"] != m["id"] || got["media"].(map[string]any)["url"] != media["url"] {
		t.Fatalf("delivered %v, sent %v", got, m)
	}
	res, err := http.Get(media["url"].(string))
	if err != nil {
		t.Fatal(err)
	}
	stored, _ := io.ReadAll(res.Body)
	res.Body.Close()
	if res.StatusCode != http.StatusOK || !bytes.Equal(stored, pic.Bytes()) {
		t.Fatalf("fetch photo: %d, %d bytes", res.StatusCode, len(stored))
	}

	// A voice note (an .m4a starts with an ftyp box).
	m4a := append([]byte{0, 0, 0, 0x1C, 'f', 't', 'y', 'p', 'M', '4', 'A', ' '}, make([]byte, 200)...)
	code, m = sendMedia(t, girl, boy.id, "voice", m4a, map[string]string{"duration_ms": "4200"})
	if code != http.StatusCreated {
		t.Fatalf("send voice: %d %v", code, m)
	}
	if v := m["media"].(map[string]any); v["content_type"] != "audio/mp4" || v["duration_ms"] != float64(4200) {
		t.Fatalf("voice media: %v", v)
	}
	boy.expect(t, "chat.message")

	// The bytes decide the type, not the kind the client claims.
	if code, m := sendMedia(t, boy, girl.id, "video", pic.Bytes(), nil); code != http.StatusUnsupportedMediaType || m["error"] != "bad_media" {
		t.Fatalf("photo sent as video: %d %v", code, m)
	}
	if code, _ := sendMedia(t, boy, girl.id, "document", pic.Bytes(), nil); code != http.StatusBadRequest {
		t.Fatalf("unknown kind: want 400, got %d", code)
	}
	// A stranger can't send into their chat.
	if code, _ := sendMedia(t, stranger, girl.id, "image", pic.Bytes(), nil); code != http.StatusForbidden {
		t.Fatalf("stranger: want 403, got %d", code)
	}

	// History has both, newest first, each with its URL.
	var hist struct {
		Messages []map[string]any `json:"messages"`
	}
	if code := call(t, "GET", "/v1/chats/"+girl.id+"/messages", boy.token, nil, &hist); code != http.StatusOK || len(hist.Messages) != 2 {
		t.Fatalf("history: %d %v", code, hist.Messages)
	}
	for i, kind := range []string{"voice", "image"} {
		md, _ := hist.Messages[i]["media"].(map[string]any)
		if md["kind"] != kind || md["url"] == "" || hist.Messages[i]["body"] != "" {
			t.Fatalf("history[%d]: %v", i, hist.Messages[i])
		}
	}

	// The friends list shows the last message as media.
	var list struct {
		Friends []map[string]any `json:"friends"`
	}
	call(t, "GET", "/v1/friends", girl.token, nil, &list)
	if len(list.Friends) != 1 || list.Friends[0]["last_message"].(map[string]any)["media"] == nil {
		t.Fatalf("friends list: %v", list.Friends)
	}
}

// Paid media: the friend sees it locked (no way to the file), can't open it
// without paying, pays once to open it, and the sender is credited the net.
func TestPaidChatMedia(t *testing.T) {
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	boy := login(t, "male", []string{"mr"}, lat, lng)
	girl := login(t, "female", []string{"mr"}, lat, lng)
	defer boy.ws.CloseNow()
	defer girl.ws.CloseNow()
	befriend(t, boy, girl)

	img := image.NewRGBA(image.Rect(0, 0, 40, 30))
	for i := range img.Pix {
		img.Pix[i] = byte(rand.Intn(256))
	}
	var pic bytes.Buffer
	_ = png.Encode(&pic, img)

	// Only the configured prices.
	if code, m := sendMedia(t, girl, boy.id, "image", pic.Bytes(), map[string]string{"price": "1234"}); code == http.StatusServiceUnavailable {
		t.Skip("storage not configured on this server")
	} else if code != http.StatusBadRequest || m["error"] != "bad_price" {
		t.Fatalf("odd price: %d %v", code, m)
	}

	const price = 2000
	code, sent := sendMedia(t, girl, boy.id, "image", pic.Bytes(), map[string]string{"price": "2000"})
	if code != http.StatusCreated {
		t.Fatalf("send paid photo: %d %v", code, sent)
	}
	id := int64(sent["id"].(float64))
	mine := sent["media"].(map[string]any)
	if mine["price"] != float64(price) || mine["key"] != nil || mine["locked"] == true {
		t.Fatalf("sender's view: %v", mine)
	}
	// The sender's link works, and the public address does not exist for them.
	fetch := func(link string) (int, []byte) {
		res, err := http.Get(base() + link)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		b, _ := io.ReadAll(res.Body)
		return res.StatusCode, b
	}
	if c, b := fetch(mine["url"].(string)); c != http.StatusOK || !bytes.Equal(b, pic.Bytes()) {
		t.Fatalf("sender's link: %d, %d bytes", c, len(b))
	}

	// The friend gets it locked: a preview, nothing that leads to the file.
	got := boy.expect(t, "chat.message")["message"].(map[string]any)["media"].(map[string]any)
	if got["locked"] != true || got["url"] != nil || got["key"] != nil || got["price"] != float64(price) {
		t.Fatalf("receiver's view: %v", got)
	}
	if p, _ := got["preview"].(string); !strings.HasPrefix(p, "data:image/jpeg;base64,") {
		t.Fatalf("no preview: %v", got)
	}
	var hist struct {
		Messages []map[string]any `json:"messages"`
	}
	call(t, "GET", "/v1/chats/"+girl.id+"/messages", boy.token, nil, &hist)
	if md := hist.Messages[0]["media"].(map[string]any); md["locked"] != true || md["url"] != nil {
		t.Fatalf("receiver's history: %v", md)
	}
	// A forged or altered link is refused.
	if c, _ := fetch(fmt.Sprintf("/v1/media/%d?exp=9999999999&sig=forged", id)); c != http.StatusForbidden {
		t.Fatalf("forged link: %d", c)
	}

	unlock := func(u *user, friend string) (int, map[string]any) {
		var out map[string]any
		c := call(t, "POST", fmt.Sprintf("/v1/chats/%s/media/%d/unlock", friend, id), u.token, nil, &out)
		return c, out
	}
	// The sender can't buy their own; nobody can without the money.
	if c, _ := unlock(girl, boy.id); c != http.StatusBadRequest {
		t.Fatalf("sender unlocking: %d", c)
	}
	if c, m := unlock(boy, girl.id); c != http.StatusPaymentRequired {
		t.Fatalf("unlock without money: %d %v", c, m)
	}

	topup(t, boy, 5000)
	boyBefore, girlBefore := balance(t, boy), earnings(t, girl)
	c, out := unlock(boy, girl.id)
	if c != http.StatusOK || out["balance"] != float64(boyBefore-price) {
		t.Fatalf("unlock: %d %v", c, out)
	}
	opened := out["message"].(map[string]any)["media"].(map[string]any)
	if opened["locked"] == true || opened["unlocked"] != true {
		t.Fatalf("unlocked view: %v", opened)
	}
	if c, b := fetch(opened["url"].(string)); c != http.StatusOK || !bytes.Equal(b, pic.Bytes()) {
		t.Fatalf("buyer's link: %d, %d bytes", c, len(b))
	}
	// The sender hears of it and gets the price minus the 30% cut.
	ev := girl.expect(t, "chat.media_unlocked")
	if ev["message_id"] != float64(id) || ev["net"] != float64(price*7/10) {
		t.Fatalf("unlock event: %v", ev)
	}
	if b := earnings(t, girl); b != girlBefore+price*7/10 {
		t.Fatalf("sender earnings %d, want %d", b, girlBefore+price*7/10)
	}
	// Paying again charges nothing.
	if c, out := unlock(boy, girl.id); c != http.StatusOK || out["balance"] != nil {
		t.Fatalf("second unlock: %d %v", c, out)
	}
	if b := balance(t, boy); b != boyBefore-price {
		t.Fatalf("charged twice: %d", b)
	}
	// Both now see it opened in the history.
	call(t, "GET", "/v1/chats/"+girl.id+"/messages", boy.token, nil, &hist)
	if md := hist.Messages[0]["media"].(map[string]any); md["unlocked"] != true || md["url"] == nil {
		t.Fatalf("buyer's history: %v", md)
	}
	call(t, "GET", "/v1/chats/"+boy.id+"/messages", girl.token, nil, &hist)
	if md := hist.Messages[0]["media"].(map[string]any); md["unlocked"] != true {
		t.Fatalf("sender's history: %v", md)
	}
}
