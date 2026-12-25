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
	data, ct, ext, ok := ReadImage(w, r, h.Uploads.Get().MaxAvatarBytes)
	if !ok {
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

// ReadImage reads a JPEG/PNG/WebP upload (multipart field "file") of at most
// max bytes. On failure it has written the error response and ok is false.
func ReadImage(w http.ResponseWriter, r *http.Request, max int64) (data []byte, contentType, ext string, ok bool) {
	r.Body = http.MaxBytesReader(w, r.Body, max+64<<10)
	f, _, err := r.FormFile("file")
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			httpx.Error(w, http.StatusRequestEntityTooLarge, "image_too_large", "image is too large")
			return nil, "", "", false
		}
		httpx.Error(w, http.StatusBadRequest, "bad_request", "send the image as multipart field \"file\"")
		return nil, "", "", false
	}
	defer f.Close()
	data, err = io.ReadAll(io.LimitReader(f, max+1))
	if err != nil {
		httpx.Error(w, http.StatusBadRequest, "bad_request", "could not read image")
		return nil, "", "", false
	}
	if int64(len(data)) > max {
		httpx.Error(w, http.StatusRequestEntityTooLarge, "image_too_large", "image is too large")
		return nil, "", "", false
	}
	// Trust the bytes, not the client's declared type.
	contentType = http.DetectContentType(data)
	ext, known := imageTypes[contentType]
	if !known {
		httpx.Error(w, http.StatusUnsupportedMediaType, "bad_image", "use a JPEG, PNG or WebP image")
		return nil, "", "", false
	}
	return data, contentType, ext, true
}
