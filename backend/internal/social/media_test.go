package social

import "testing"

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
