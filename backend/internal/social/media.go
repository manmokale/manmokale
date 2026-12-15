package social

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"strconv"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/storage"
)

// Kinds of chat media.
const (
	MediaImage = "image"
	MediaVideo = "video"
	MediaVoice = "voice"
)

const (
	// MaxVoiceBytes caps a voice note (AAC at ~64 kbps: about 10 minutes).
	MaxVoiceBytes = 10 << 20
	// MaxMediaDurationMS caps the length the app reports for a voice note or video.
	MaxMediaDurationMS = 15 * 60 * 1000
)

// MsgMedia: the message is a photo, video or voice note. Key is the object
// in the store; URL is filled in when the message is read.
type MsgMedia struct {
	Kind        string `json:"kind"`
	Key         string `json:"key"`
	URL         string `json:"url,omitempty"`
	ContentType string `json:"content_type"`
	Size        int64  `json:"size"`
	DurationMS  int    `json:"duration_ms,omitempty"`
	Width       int    `json:"width,omitempty"`
	Height      int    `json:"height,omitempty"`
}

// mediaURL sets the public URL of m's media, if it has any.
func (s *Service) mediaURL(m *Message) {
	if m.Media != nil {
		m.Media.URL = s.Users.AvatarBase + m.Media.Key
	}
}

// SendMedia stores a message carrying already-uploaded media and delivers it.
func (s *Service) SendMedia(ctx context.Context, me, other string, media *MsgMedia) (*Message, error) {
	if err := s.requireFriends(ctx, me, other); err != nil {
		return nil, err
	}
	a, b := pair(me, other)
	m := &Message{From: me, To: other, Media: media}
	if err := s.Pool.QueryRow(ctx, `
		INSERT INTO messages (user_a, user_b, sender, body, media) VALUES ($1, $2, $3, '', $4)
		RETURNING id, created_at`, a, b, me, media).Scan(&m.ID, &m.CreatedAt); err != nil {
		return nil, err
	}
	s.mediaURL(m)
	s.Notify.Send(other, map[string]any{"type": "chat.message", "message": m})
	return m, nil
}

// sniffMedia names a file's type from its first bytes, not the client's
// word, and only for types the app can show for that kind.
func sniffMedia(kind string, head []byte) (contentType, ext string, ok bool) {
	isoBMFF := len(head) >= 12 && bytes.Equal(head[4:8], []byte("ftyp"))
	webm := bytes.HasPrefix(head, []byte{0x1A, 0x45, 0xDF, 0xA3})
	switch kind {
	case MediaImage:
		switch http.DetectContentType(head) {
		case "image/jpeg":
			return "image/jpeg", ".jpg", true
		case "image/png":
			return "image/png", ".png", true
		case "image/webp":
			return "image/webp", ".webp", true
		}
	case MediaVideo:
		switch {
		case isoBMFF && bytes.Equal(head[8:12], []byte("qt  ")):
			return "video/quicktime", ".mov", true
		case isoBMFF:
			return "video/mp4", ".mp4", true
		case webm:
			return "video/webm", ".webm", true
		}
	case MediaVoice:
		switch {
		case isoBMFF:
			return "audio/mp4", ".m4a", true
		case webm:
			return "audio/webm", ".webm", true
		case bytes.HasPrefix(head, []byte("OggS")):
			return "audio/ogg", ".ogg", true
		}
	}
	return "", "", false
}

// MediaHandler takes chat photo, video and voice uploads.
type MediaHandler struct {
	Svc   *Service
	Store *storage.Store // nil = media disabled
	// MaxImageBytes caps a photo (the app resizes first); MaxVideoBytes a video.
	MaxImageBytes, MaxVideoBytes int64
}

func (h *MediaHandler) limit(kind string) int64 {
	switch kind {
	case MediaImage:
		return h.MaxImageBytes
	case MediaVoice:
		return MaxVoiceBytes
	case MediaVideo:
		return h.MaxVideoBytes
	}
	return 0
}

// Send: POST /v1/chats/{id}/media, multipart: field "file", and form values
// kind (image|video|voice), duration_ms, width, height (optional).
func (h *MediaHandler) Send(w http.ResponseWriter, r *http.Request) {
	if h.Store == nil {
		httpx.Error(w, http.StatusServiceUnavailable, "media_disabled", "media is not enabled")
		return
	}
	me, other := ids(r)
	// Before taking the upload: no point storing a file nobody may receive.
	if err := h.Svc.requireFriends(r.Context(), me, other); err != nil {
		(&Handler{Svc: h.Svc}).fail(w, r, err)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, max(h.MaxImageBytes, MaxVoiceBytes, h.MaxVideoBytes)+1<<20)
	// Up to 8 MB in memory; bigger files go to a temporary file.
	if err := r.ParseMultipartForm(8 << 20); err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			httpx.Error(w, http.StatusRequestEntityTooLarge, "media_too_large", "file is too large")
			return
		}
		httpx.Error(w, http.StatusBadRequest, "bad_request", "send the file as multipart field \"file\"")
		return
	}
	defer r.MultipartForm.RemoveAll()
	kind := r.FormValue("kind")
	lim := h.limit(kind)
	if lim == 0 {
		httpx.Error(w, http.StatusBadRequest, "bad_request", "kind must be image, video or voice")
		return
	}
	f, fh, err := r.FormFile("file")
	if err != nil {
		httpx.Error(w, http.StatusBadRequest, "bad_request", "send the file as multipart field \"file\"")
		return
	}
	defer f.Close()
	if fh.Size > lim {
		httpx.Error(w, http.StatusRequestEntityTooLarge, "media_too_large", "file is too large")
		return
	}
	head := make([]byte, 512)
	n, _ := io.ReadFull(f, head)
	ct, ext, ok := sniffMedia(kind, head[:n])
	if !ok {
		httpx.Error(w, http.StatusUnsupportedMediaType, "bad_media", "this file type can't be sent")
		return
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	media := &MsgMedia{Kind: kind, ContentType: ct, Size: fh.Size}
	media.DurationMS = formInt(r, "duration_ms", 0, MaxMediaDurationMS)
	media.Width = formInt(r, "width", 0, 20000)
	media.Height = formInt(r, "height", 0, 20000)
	media.Key, err = h.Store.PutFile(r.Context(), "chat", me, f, fh.Size, ct, ext)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	m, err := h.Svc.SendMedia(r.Context(), me, other, media)
	if err != nil {
		_ = h.Store.Remove(r.Context(), media.Key)
		(&Handler{Svc: h.Svc}).fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusCreated, m)
}

// formInt reads an optional whole number form value, clamped to [lo, hi].
func formInt(r *http.Request, name string, lo, hi int) int {
	v, err := strconv.Atoi(r.FormValue(name))
	if err != nil {
		return lo
	}
	return min(max(v, lo), hi)
}
