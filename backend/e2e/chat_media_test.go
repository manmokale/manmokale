//go:build e2e

package e2e

import (
	"bytes"
	"encoding/json"
	"image"
	"image/png"
	"io"
	"math/rand"
	"mime/multipart"
	"net/http"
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
