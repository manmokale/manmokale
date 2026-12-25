package social

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"github.com/pavanyewale/manmokale/backend/internal/appcfg"
	"github.com/pavanyewale/manmokale/backend/internal/live"
	"image"
	"image/color"
	"image/jpeg"
	_ "image/png" // decode PNG photos for previews
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/storage"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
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
	// mediaLinkTTL is how long a link to paid media works at most. Links
	// are cut on 6-hour steps, so one stays the same (and cached) for hours.
	mediaLinkTTL  = 12 * time.Hour
	mediaLinkStep = 6 * time.Hour
)

var (
	ErrMessageNotFound = errors.New("message_not_found")
	ErrNotPaidMedia    = errors.New("not_paid_media")
	ErrBadPrice        = errors.New("bad_price")
)

// PaidMedia charges for opening chat media (the wallet).
type PaidMedia interface {
	MediaPriceAllowed(price int64) bool
	UnlockMedia(ctx context.Context, buyer, seller string, messageID, price int64) (*wallet.Unlock, error)
	UnlockStory(ctx context.Context, buyer, seller, storyID string, price int64) (*wallet.Unlock, error)
}

// MsgMedia: the message is a photo, video or voice note. Key is the object
// in the store. URL, Locked and Unlocked are set per viewer, when read.
//
// Paid media (Price > 0) is never served from its public URL: the sender and
// a friend who paid get a signed link that expires; a friend who hasn't paid
// gets Locked, with no key or link, and Preview for a photo.
type MsgMedia struct {
	Kind        string `json:"kind"`
	Key         string `json:"key,omitempty"`
	URL         string `json:"url,omitempty"`
	ContentType string `json:"content_type"`
	Size        int64  `json:"size"`
	DurationMS  int    `json:"duration_ms,omitempty"`
	Width       int    `json:"width,omitempty"`
	Height      int    `json:"height,omitempty"`
	Price       int64  `json:"price,omitempty"`
	// A tiny JPEG (data URI) of a paid photo, shown blurred while locked.
	Preview  string `json:"preview,omitempty"`
	Locked   bool   `json:"locked,omitempty"`
	Unlocked bool   `json:"unlocked,omitempty"` // the friend has paid for it
}

// viewMedia readies m's media for viewer. unlocked: the receiver has paid.
func (s *Service) viewMedia(m *Message, viewer string, unlocked bool) {
	md := m.Media
	if md == nil {
		return
	}
	if md.Price == 0 {
		md.URL = s.Users.AvatarBase + md.Key
		return
	}
	md.Key = "" // the public address of paid media stays on the server
	md.Unlocked = unlocked
	if viewer == m.From || unlocked {
		md.URL = s.mediaLink(m.ID, time.Now())
	} else {
		md.Locked = true
	}
}

// viewFor is a copy of m (media included) as viewer sees it.
func (s *Service) viewFor(m Message, viewer string, unlocked bool) *Message {
	if m.Media != nil {
		md := *m.Media
		m.Media = &md
	}
	s.viewMedia(&m, viewer, unlocked)
	return &m
}

// mediaLink is the signed path that serves message id's paid media.
func (s *Service) mediaLink(id int64, now time.Time) string {
	exp := now.Truncate(mediaLinkStep).Add(mediaLinkTTL).Unix()
	return fmt.Sprintf("/v1/media/%d?exp=%d&sig=%s", id, exp, s.mediaSig(id, exp))
}

func (s *Service) mediaSig(id, exp int64) string {
	return s.mediaSigOf(fmt.Sprintf("media:%d:%d", id, exp))
}

// mediaSigOf signs msg with the media secret (the sig of a signed link).
func (s *Service) mediaSigOf(msg string) string {
	mac := hmac.New(sha256.New, s.MediaSecret)
	mac.Write([]byte(msg))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil)[:18])
}

// validMediaLink reports whether sig signs id until exp, and exp is ahead.
func (s *Service) validMediaLink(id, exp int64, sig string, now time.Time) bool {
	return len(s.MediaSecret) > 0 && now.Unix() <= exp &&
		hmac.Equal([]byte(sig), []byte(s.mediaSig(id, exp)))
}

// SendMedia stores a message carrying already-uploaded media and delivers it.
func (s *Service) SendMedia(ctx context.Context, me, other string, media *MsgMedia) (*Message, error) {
	if err := s.requireFriends(ctx, me, other); err != nil {
		return nil, err
	}
	a, b := pair(me, other)
	m := Message{From: me, To: other, Media: media}
	if err := s.Pool.QueryRow(ctx, `
		INSERT INTO messages (user_a, user_b, sender, body, media) VALUES ($1, $2, $3, '', $4)
		RETURNING id, created_at`, a, b, me, media).Scan(&m.ID, &m.CreatedAt); err != nil {
		return nil, err
	}
	s.Notify.Send(other, map[string]any{"type": "chat.message", "message": s.viewFor(m, other, false)})
	return s.viewFor(m, me, false), nil
}

// UnlockMedia: I pay to open their paid photo, video or voice note in our
// chat. Paying twice charges once. Returns the message, opened, and the
// payment (nil when it was already paid for).
func (s *Service) UnlockMedia(ctx context.Context, me, other string, id int64) (*Message, *wallet.Unlock, error) {
	if s.Paid == nil {
		return nil, nil, wallet.ErrDisabled
	}
	if err := s.requireFriends(ctx, me, other); err != nil {
		return nil, nil, err
	}
	a, b := pair(me, other)
	m := Message{ID: id, To: me}
	err := s.Pool.QueryRow(ctx, `
		SELECT sender, body, created_at, read_at, media FROM messages
		WHERE id=$1 AND user_a=$2 AND user_b=$3`, id, a, b).
		Scan(&m.From, &m.Body, &m.CreatedAt, &m.ReadAt, &m.Media)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil, ErrMessageNotFound
	}
	if err != nil {
		return nil, nil, err
	}
	if m.Media == nil || m.Media.Price <= 0 || m.From != other {
		return nil, nil, ErrNotPaidMedia
	}
	u, err := s.Paid.UnlockMedia(ctx, me, other, id, m.Media.Price)
	switch {
	case errors.Is(err, wallet.ErrAlreadyUnlocked):
		u = nil
	case err != nil:
		return nil, nil, err
	default:
		s.Notify.Send(other, map[string]any{
			"type": "chat.media_unlocked", "message_id": id, "user_id": me, "kind": m.Media.Kind,
			"price": u.Price, "net": u.Net,
		})
	}
	return s.viewFor(m, me, true), u, nil
}

// mediaObject is the stored key and type of message id's media.
func (s *Service) mediaObject(ctx context.Context, id int64) (*MsgMedia, error) {
	var md *MsgMedia
	err := s.Pool.QueryRow(ctx, `SELECT media FROM messages WHERE id=$1`, id).Scan(&md)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && md == nil) {
		return nil, ErrMessageNotFound
	}
	return md, err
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

// previewSide is the longest side of a paid photo's preview, in pixels:
// enough for a blurred hint of it, too little to see it.
const previewSide = 16

// photoPreview shrinks a JPEG or PNG to a tiny JPEG data URI ("" if it
// can't be read; the app then shows a plain lock).
func photoPreview(data []byte) string {
	src, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return ""
	}
	sb := src.Bounds()
	w, h := previewSide, previewSide
	if sb.Dx() > sb.Dy() {
		h = max(1, previewSide*sb.Dy()/sb.Dx())
	} else {
		w = max(1, previewSide*sb.Dx()/sb.Dy())
	}
	dst := image.NewRGBA(image.Rect(0, 0, w, h))
	// Each preview pixel is the average of its block of the photo.
	for y := range h {
		y0, y1 := sb.Min.Y+y*sb.Dy()/h, sb.Min.Y+(y+1)*sb.Dy()/h
		for x := range w {
			x0, x1 := sb.Min.X+x*sb.Dx()/w, sb.Min.X+(x+1)*sb.Dx()/w
			var r, g, b, n uint64
			// Every 4th pixel each way is plenty for an average.
			for yy := y0; yy < max(y1, y0+1); yy += 4 {
				for xx := x0; xx < max(x1, x0+1); xx += 4 {
					cr, cg, cb, _ := src.At(xx, yy).RGBA()
					r, g, b, n = r+uint64(cr), g+uint64(cg), b+uint64(cb), n+1
				}
			}
			dst.Set(x, y, color.RGBA{uint8(r / n >> 8), uint8(g / n >> 8), uint8(b / n >> 8), 255})
		}
	}
	var out bytes.Buffer
	if err := jpeg.Encode(&out, dst, &jpeg.Options{Quality: 60}); err != nil {
		return ""
	}
	return "data:image/jpeg;base64," + base64.StdEncoding.EncodeToString(out.Bytes())
}

// MediaHandler takes chat photo, video and voice uploads, unlocks paid ones,
// and serves paid ones by their signed links.
type MediaHandler struct {
	Svc   *Service
	Store *storage.Store // nil = media disabled
	// Uploads caps a photo (the app resizes first) and a video (live settings).
	Uploads *live.Value[appcfg.Uploads]
}

func (h *MediaHandler) limit(kind string) int64 {
	switch kind {
	case MediaImage:
		return h.Uploads.Get().MaxAvatarBytes
	case MediaVoice:
		return MaxVoiceBytes
	case MediaVideo:
		return h.Uploads.Get().MaxMediaBytes
	}
	return 0
}

func (h *MediaHandler) fail(w http.ResponseWriter, r *http.Request, err error) {
	switch {
	case errors.Is(err, ErrMessageNotFound):
		httpx.Error(w, http.StatusNotFound, "message_not_found", "no such message")
	case errors.Is(err, ErrNotPaidMedia):
		httpx.Error(w, http.StatusBadRequest, "not_paid_media", "this message has nothing to pay for")
	case errors.Is(err, ErrBadPrice):
		httpx.Error(w, http.StatusBadRequest, "bad_price", "that price can't be used")
	case errors.Is(err, wallet.ErrDisabled):
		httpx.Error(w, http.StatusServiceUnavailable, "paid_media_disabled", "paid media is off")
	default:
		(&Handler{Svc: h.Svc}).fail(w, r, err)
	}
}

// Send: POST /v1/chats/{id}/media, multipart: field "file", and form values
// kind (image|video|voice), price (0 = free), duration_ms, width, height.
func (h *MediaHandler) Send(w http.ResponseWriter, r *http.Request) {
	if h.Store == nil {
		httpx.Error(w, http.StatusServiceUnavailable, "media_disabled", "media is not enabled")
		return
	}
	me, other := ids(r)
	// Before taking the upload: no point storing a file nobody may receive.
	if err := h.Svc.requireFriends(r.Context(), me, other); err != nil {
		h.fail(w, r, err)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, max(h.Uploads.Get().MaxAvatarBytes, MaxVoiceBytes, h.Uploads.Get().MaxMediaBytes)+1<<20)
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
	price, _ := strconv.ParseInt(r.FormValue("price"), 10, 64)
	if price != 0 && (h.Svc.Paid == nil || !h.Svc.Paid.MediaPriceAllowed(price)) {
		h.fail(w, r, ErrBadPrice)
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
	media := &MsgMedia{Kind: kind, ContentType: ct, Size: fh.Size, Price: price}
	if price > 0 && kind == MediaImage {
		// A photo is at most a few MB: read it whole for its preview.
		if _, err := f.Seek(0, io.SeekStart); err == nil {
			if data, err := io.ReadAll(f); err == nil {
				media.Preview = photoPreview(data)
			}
		}
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		httpx.Internal(w, r, err)
		return
	}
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
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusCreated, m)
}

// Unlock: POST /v1/chats/{id}/media/{msg}/unlock: pay to open their paid
// media. Returns the message, now with its link, and my balance.
func (h *MediaHandler) Unlock(w http.ResponseWriter, r *http.Request) {
	me, other := ids(r)
	id, err := strconv.ParseInt(chi.URLParam(r, "msg"), 10, 64)
	if err != nil {
		h.fail(w, r, ErrMessageNotFound)
		return
	}
	m, u, err := h.Svc.UnlockMedia(r.Context(), me, other, id)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	out := map[string]any{"message": m}
	if u != nil {
		out["balance"] = u.Balance
	}
	httpx.JSON(w, http.StatusOK, out)
}

// Serve: GET /v1/media/{msg}?exp=&sig= serves paid media. No login: the
// signed link is the permission (players and image loaders can't send a
// token), and only the sender and a friend who paid are given one.
func (h *MediaHandler) Serve(w http.ResponseWriter, r *http.Request) {
	id, err1 := strconv.ParseInt(chi.URLParam(r, "msg"), 10, 64)
	exp, err2 := strconv.ParseInt(r.URL.Query().Get("exp"), 10, 64)
	if err1 != nil || err2 != nil || !h.Svc.validMediaLink(id, exp, r.URL.Query().Get("sig"), time.Now()) {
		httpx.Error(w, http.StatusForbidden, "link_expired", "this link has expired")
		return
	}
	if h.Store == nil {
		httpx.Error(w, http.StatusServiceUnavailable, "media_disabled", "media is not enabled")
		return
	}
	md, err := h.Svc.mediaObject(r.Context(), id)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	obj, err := h.Store.Get(r.Context(), md.Key)
	if err != nil {
		slog.Warn("open chat media", "message", id, "err", err)
		httpx.Error(w, http.StatusNotFound, "message_not_found", "no such media")
		return
	}
	defer obj.Close()
	w.Header().Set("Content-Type", md.ContentType)
	// Only this device keeps it, and only until the link expires anyway.
	w.Header().Set("Cache-Control", "private, max-age=3600")
	http.ServeContent(w, r, "", obj.Modified, obj)
}

// formInt reads an optional whole number form value, clamped to [lo, hi].
func formInt(r *http.Request, name string, lo, hi int) int {
	v, err := strconv.Atoi(r.FormValue(name))
	if err != nil {
		return lo
	}
	return min(max(v, lo), hi)
}
