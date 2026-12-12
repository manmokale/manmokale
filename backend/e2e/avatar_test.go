//go:build e2e

package e2e

import (
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"mime/multipart"
	"net/http"
	"testing"
)

func TestAvatar(t *testing.T) {
	u := login(t, "female", []string{"en"}, 1, 1)
	defer u.ws.CloseNow()

	img := image.NewRGBA(image.Rect(0, 0, 32, 32))
	for i := range img.Pix {
		img.Pix[i] = 200
	}
	img.Set(5, 5, color.Black)
	var pic bytes.Buffer
	_ = png.Encode(&pic, img)

	upload := func(data []byte) (int, map[string]any) {
		var body bytes.Buffer
		w := multipart.NewWriter(&body)
		fw, _ := w.CreateFormFile("file", "me.png")
		fw.Write(data)
		w.Close()
		req, _ := http.NewRequest("POST", base()+"/v1/me/avatar", &body)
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

	code, me := upload(pic.Bytes())
	if code == http.StatusServiceUnavailable {
		t.Skip("storage not configured on this server")
	}
	url, _ := me["avatar_url"].(string)
	if code != 200 || url == "" {
		t.Fatalf("upload: %d %v", code, me)
	}
	res, err := http.Get(url)
	if err != nil || res.StatusCode != 200 || res.Header.Get("Content-Type") != "image/png" {
		t.Fatalf("public photo not readable: %v %v", err, res)
	}
	res.Body.Close()

	if code, out := upload([]byte("not an image")); code != http.StatusUnsupportedMediaType {
		t.Fatalf("non-image accepted: %d %v", code, out)
	}

	var after map[string]any
	if c := call(t, "DELETE", "/v1/me/avatar", u.token, nil, &after); c != 200 || after["avatar_url"] != nil {
		t.Fatalf("delete: %d %v", c, after)
	}
	if res, _ := http.Get(url); res == nil || res.StatusCode != 404 {
		t.Fatalf("old photo still served after delete")
	}
}
