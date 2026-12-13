package social

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/storage"
	"github.com/pavanyewale/manmokale/backend/internal/user"
)

const (
	// StoryTTL is how long a story stays up, like Instagram's.
	StoryTTL = 24 * time.Hour
	// MaxStories is how many live stories one person can have.
	MaxStories = 20
)

var (
	ErrTooManyStories = errors.New("too_many_stories")
	ErrStoryNotFound  = errors.New("story_not_found")
)

// Story is one photo on a profile. Seen is for the viewer; Views only for the owner.
type Story struct {
	ID        string    `json:"id"`
	URL       string    `json:"url"`
	CreatedAt time.Time `json:"created_at"`
	ExpiresAt time.Time `json:"expires_at"`
	Seen      bool      `json:"seen"`
	Views     *int      `json:"views,omitempty"`
}

// Stories returns owner's live stories, oldest first, if viewer may see them.
func (s *Service) Stories(ctx context.Context, viewer, owner string) ([]Story, error) {
	if ok, err := s.canSee(ctx, viewer, owner); err != nil {
		return nil, err
	} else if !ok {
		return nil, ErrPrivate
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT st.id, st.image_key, st.created_at, st.expires_at,
		       EXISTS (SELECT 1 FROM story_views v WHERE v.story_id=st.id AND v.viewer_id=$2),
		       (SELECT count(*) FROM story_views v WHERE v.story_id=st.id)
		FROM stories st WHERE st.user_id=$1 AND st.expires_at > now()
		ORDER BY st.created_at`, owner, viewer)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Story{}
	for rows.Next() {
		var st Story
		var key string
		var views int
		if err := rows.Scan(&st.ID, &key, &st.CreatedAt, &st.ExpiresAt, &st.Seen, &views); err != nil {
			return nil, err
		}
		st.URL = s.Users.AvatarBase + key
		if viewer == owner {
			st.Seen, st.Views = true, &views
		}
		out = append(out, st)
	}
	return out, rows.Err()
}

// AddStory records an uploaded photo as a new story of uid.
func (s *Service) AddStory(ctx context.Context, uid, key string) (*Story, error) {
	var n int
	if err := s.Pool.QueryRow(ctx, `SELECT count(*) FROM stories WHERE user_id=$1 AND expires_at > now()`, uid).
		Scan(&n); err != nil {
		return nil, err
	}
	if n >= MaxStories {
		return nil, ErrTooManyStories
	}
	st := &Story{URL: s.Users.AvatarBase + key, Seen: true, Views: new(int)}
	err := s.Pool.QueryRow(ctx, `
		INSERT INTO stories (user_id, image_key, expires_at) VALUES ($1, $2, now() + make_interval(secs => $3))
		RETURNING id, created_at, expires_at`, uid, key, StoryTTL.Seconds()).Scan(&st.ID, &st.CreatedAt, &st.ExpiresAt)
	return st, err
}

// DeleteStory removes one of uid's stories and returns its image key.
func (s *Service) DeleteStory(ctx context.Context, uid, id string) (string, error) {
	var key string
	err := s.Pool.QueryRow(ctx, `DELETE FROM stories WHERE id=$1 AND user_id=$2 RETURNING image_key`, id, uid).Scan(&key)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrStoryNotFound
	}
	return key, err
}

// MarkSeen records that viewer opened a story (not their own).
func (s *Service) MarkSeen(ctx context.Context, viewer, id string) error {
	var owner string
	err := s.Pool.QueryRow(ctx, `SELECT user_id FROM stories WHERE id=$1 AND expires_at > now()`, id).Scan(&owner)
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrStoryNotFound
	}
	if err != nil || owner == viewer {
		return err
	}
	if ok, err := s.canSee(ctx, viewer, owner); err != nil {
		return err
	} else if !ok {
		return ErrStoryNotFound
	}
	_, err = s.Pool.Exec(ctx, `INSERT INTO story_views (story_id, viewer_id) VALUES ($1, $2) ON CONFLICT DO NOTHING`, id, viewer)
	return err
}

// ExpireStories deletes stories past their day and their photos.
func (s *Service) ExpireStories(ctx context.Context, store *storage.Store) (int, error) {
	rows, err := s.Pool.Query(ctx, `DELETE FROM stories WHERE expires_at <= now() RETURNING image_key`)
	if err != nil {
		return 0, err
	}
	var keys []string
	for rows.Next() {
		var k string
		if rows.Scan(&k) == nil {
			keys = append(keys, k)
		}
	}
	rows.Close()
	for _, k := range keys {
		if err := store.Remove(ctx, k); err != nil {
			slog.Warn("remove expired story", "key", k, "err", err) // orphaned object; harmless
		}
	}
	return len(keys), rows.Err()
}

// RunStoryExpiry removes expired stories every few minutes until ctx ends.
func (s *Service) RunStoryExpiry(ctx context.Context, store *storage.Store) {
	t := time.NewTicker(5 * time.Minute)
	defer t.Stop()
	for {
		if n, err := s.ExpireStories(ctx, store); err != nil {
			slog.Error("expire stories", "err", err)
		} else if n > 0 {
			slog.Info("expired stories", "count", n)
		}
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

// ---------------------------------------------------------------- HTTP

// StoryHandler serves stories; uploads need the photo store.
type StoryHandler struct {
	Svc      *Service
	Store    *storage.Store // nil = photos disabled
	MaxBytes int64
}

func (h *StoryHandler) fail(w http.ResponseWriter, r *http.Request, err error) {
	switch {
	case errors.Is(err, ErrTooManyStories):
		httpx.Error(w, http.StatusConflict, "too_many_stories", "delete a story first")
	case errors.Is(err, ErrStoryNotFound):
		httpx.Error(w, http.StatusNotFound, "story_not_found", "story not found")
	default:
		(&Handler{Svc: h.Svc}).fail(w, r, err)
	}
}

// Mine: GET /v1/me/stories (with view counts).
func (h *StoryHandler) Mine(w http.ResponseWriter, r *http.Request) {
	uid := httpx.UserID(r.Context())
	out, err := h.Svc.Stories(r.Context(), uid, uid)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"stories": out})
}

// Add: POST /v1/me/stories, multipart field "file" (JPEG/PNG/WebP).
func (h *StoryHandler) Add(w http.ResponseWriter, r *http.Request) {
	if h.Store == nil {
		httpx.Error(w, http.StatusServiceUnavailable, "storage_disabled", "photos are not enabled")
		return
	}
	uid := httpx.UserID(r.Context())
	data, ct, ext, ok := user.ReadImage(w, r, h.MaxBytes)
	if !ok {
		return
	}
	key, err := h.Store.PutImage(r.Context(), "stories", uid, data, ct, ext)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	st, err := h.Svc.AddStory(r.Context(), uid, key)
	if err != nil {
		_ = h.Store.Remove(r.Context(), key)
		h.fail(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusCreated, st)
}

// Delete: DELETE /v1/me/stories/{id}
func (h *StoryHandler) Delete(w http.ResponseWriter, r *http.Request) {
	key, err := h.Svc.DeleteStory(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"))
	if err != nil {
		h.fail(w, r, err)
		return
	}
	if err := h.Store.Remove(r.Context(), key); err != nil {
		slog.Warn("remove story photo", "key", key, "err", err)
	}
	w.WriteHeader(http.StatusNoContent)
}

// Seen: POST /v1/stories/{id}/seen
func (h *StoryHandler) Seen(w http.ResponseWriter, r *http.Request) {
	if err := h.Svc.MarkSeen(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id")); err != nil {
		h.fail(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
