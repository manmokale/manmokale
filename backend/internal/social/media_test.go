package social

import (
	"bytes"
	"encoding/base64"
	"image"
	"image/jpeg"
	"image/png"
	"net/url"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestSniffMedia(t *testing.T) {
	ftyp := func(brand string) []byte {
		return append([]byte{0, 0, 0, 0x20, 'f', 't', 'y', 'p'}, brand...)
	}
	jpeg := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10, 'J', 'F', 'I', 'F', 0}
	webm := []byte{0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81}
	cases := []struct {
		name, kind string
		head       []byte
		ct, ext    string
	}{
		{"jpeg photo", MediaImage, jpeg, "image/jpeg", ".jpg"},
		{"mp4 video", MediaVideo, ftyp("isom"), "video/mp4", ".mp4"},
		{"iphone mov", MediaVideo, ftyp("qt  "), "video/quicktime", ".mov"},
		{"webm video", MediaVideo, webm, "video/webm", ".webm"},
		{"m4a voice", MediaVoice, ftyp("M4A "), "audio/mp4", ".m4a"},
		{"webm voice", MediaVoice, webm, "audio/webm", ".webm"},
		{"ogg voice", MediaVoice, []byte("OggS\x00\x02"), "audio/ogg", ".ogg"},
		// The kind must match the bytes.
		{"jpeg as video", MediaVideo, jpeg, "", ""},
		{"mp4 as photo", MediaImage, ftyp("isom"), "", ""},
		{"text as voice", MediaVoice, []byte("hello there"), "", ""},
		{"unknown kind", "file", jpeg, "", ""},
		{"empty", MediaImage, nil, "", ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			ct, ext, ok := sniffMedia(c.kind, c.head)
			if ok != (c.ct != "") || ct != c.ct || ext != c.ext {
				t.Fatalf("sniffMedia(%s) = %q %q %v, want %q %q", c.kind, ct, ext, ok, c.ct, c.ext)
			}
		})
	}
}

func TestMediaLinks(t *testing.T) {
	s := &Service{MediaSecret: []byte("secret")}
	now := time.Date(2026, 12, 15, 10, 30, 0, 0, time.UTC)
	link := s.mediaLink(42, now)
	u, err := url.Parse(link)
	if err != nil || u.Path != "/v1/media/42" {
		t.Fatalf("link %q", link)
	}
	exp, _ := strconv.ParseInt(u.Query().Get("exp"), 10, 64)
	sig := u.Query().Get("sig")
	if !s.validMediaLink(42, exp, sig, now) {
		t.Fatal("fresh link refused")
	}
	// Stable within its 6-hour step (so it caches), and valid 6 to 12 hours.
	if s.mediaLink(42, now.Add(time.Hour)) != link {
		t.Fatal("link changed within its step")
	}
	if d := time.Unix(exp, 0).Sub(now); d < mediaLinkTTL-mediaLinkStep || d > mediaLinkTTL {
		t.Fatalf("link lasts %v", d)
	}
	for name, ok := range map[string]bool{
		"expired":       s.validMediaLink(42, exp, sig, time.Unix(exp+1, 0)),
		"other message": s.validMediaLink(43, exp, sig, now),
		"longer expiry": s.validMediaLink(42, exp+3600, sig, now),
		"forged":        s.validMediaLink(42, exp, "AAAAAAAAAAAAAAAAAAAAAAAA", now),
		"other secret":  (&Service{MediaSecret: []byte("x")}).validMediaLink(42, exp, sig, now),
		"no secret":     (&Service{}).validMediaLink(42, exp, (&Service{}).mediaSig(42, exp), now),
	} {
		if ok {
			t.Errorf("%s: accepted", name)
		}
	}
}

func TestPhotoPreview(t *testing.T) {
	img := image.NewRGBA(image.Rect(0, 0, 400, 200))
	for i := range img.Pix {
		img.Pix[i] = 200
	}
	var b bytes.Buffer
	_ = png.Encode(&b, img)
	p := photoPreview(b.Bytes())
	if !strings.HasPrefix(p, "data:image/jpeg;base64,") || len(p) > 2000 {
		t.Fatalf("preview: %d bytes %.40q", len(p), p)
	}
	raw, _ := base64.StdEncoding.DecodeString(strings.TrimPrefix(p, "data:image/jpeg;base64,"))
	got, err := jpeg.Decode(bytes.NewReader(raw))
	if err != nil || got.Bounds().Dx() != previewSide || got.Bounds().Dy() != previewSide/2 {
		t.Fatalf("preview image: %v %v", got.Bounds(), err)
	}
	if photoPreview([]byte("not a photo")) != "" {
		t.Fatal("preview of junk")
	}
}
