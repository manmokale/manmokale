package user

import (
	"errors"
	"io"
	"log/slog"
	"net/http"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/storage"
)

var imageTypes = map[string]string{"image/jpeg": ".jpg", "image/png": ".png", "image/webp": ".webp"}

// UploadAvatar: multipart field "file" (JPEG/PNG/WebP, size-capped).
// The new picture replaces the old one, which is then deleted.
func (h *Handler) UploadAvatar(w http.ResponseWriter, r *http.Request) {
	if h.Store == nil {
		httpx.Error(w, http.StatusServiceUnavailable, "storage_disabled", "profile pictures are not enabled")
		return
	}
	uid := httpx.UserID(r.Context())
	r.Body = http.MaxBytesReader(w, r.Body, h.MaxAvatarBytes+64<<10)
	f, _, err := r.FormFile("file")
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			httpx.Error(w, http.StatusRequestEntityTooLarge, "image_too_large", "image is too large")
			return
		}
		httpx.Error(w, http.StatusBadRequest, "bad_request", "send the image as multipart field \"file\"")
		return
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, h.MaxAvatarBytes+1))
	if err != nil {
		httpx.Error(w, http.StatusBadRequest, "bad_request", "could not read image")
		return
	}
	if int64(len(data)) > h.MaxAvatarBytes {
		httpx.Error(w, http.StatusRequestEntityTooLarge, "image_too_large", "image is too large")
		return
	}
	// Trust the bytes, not the client's declared type.
	ct := http.DetectContentType(data)
	ext, ok := imageTypes[ct]
	if !ok {
		httpx.Error(w, http.StatusUnsupportedMediaType, "bad_image", "use a JPEG, PNG or WebP image")
		return
	}
	key, err := h.Store.PutAvatar(r.Context(), uid, data, ct, ext)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	old, err := h.Repo.SetAvatar(r.Context(), uid, &key)
	if err != nil {
		_ = h.Store.Remove(r.Context(), key)
		httpx.Internal(w, r, err)
		return
	}
	h.removeOld(r, old)
	h.GetMe(w, r)
}

func (h *Handler) DeleteAvatar(w http.ResponseWriter, r *http.Request) {
	old, err := h.Repo.SetAvatar(r.Context(), httpx.UserID(r.Context()), nil)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	h.removeOld(r, old)
	h.GetMe(w, r)
}

func (h *Handler) removeOld(r *http.Request, key string) {
	if err := h.Store.Remove(r.Context(), key); err != nil && !errors.Is(err, storage.ErrDisabled) {
		slog.Warn("remove old avatar", "key", key, "err", err) // orphaned object; harmless
	}
}
