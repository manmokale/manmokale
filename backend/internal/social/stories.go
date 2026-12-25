package social

import (
	"context"
	"crypto/hmac"
	"errors"
	"fmt"
	"github.com/pavanyewale/manmokale/backend/internal/appcfg"
	"github.com/pavanyewale/manmokale/backend/internal/live"
	"log/slog"
	"net/http"
	"strconv"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/storage"
	"github.com/pavanyewale/manmokale/backend/internal/user"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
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
//
// A paid story (Price > 0) is never served from its public URL: the owner and
// a viewer who paid get a signed link that expires; anyone else gets Locked,
// no URL, and a tiny blurred Preview.
type Story struct {
	ID        string    `json:"id"`
	URL       string    `json:"url,omitempty"`
	CreatedAt time.Time `json:"created_at"`
	ExpiresAt time.Time `json:"expires_at"`
	Seen      bool      `json:"seen"`
	Views     *int      `json:"views,omitempty"`
	Price     int64     `json:"price,omitempty"`
	Preview   string    `json:"preview,omitempty"`
	Locked    bool      `json:"locked,omitempty"`
	Unlocked  bool      `json:"unlocked,omitempty"` // the viewer has paid for it
	// Only for the owner of a paid story: how many paid, and what they earned.
	Buyers *int   `json:"buyers,omitempty"`
	Earned *int64 `json:"earned,omitempty"`
}

// viewStory sets st's URL (or lock) for viewer, from its stored key.
func (s *Service) viewStory(st *Story, key string, owner bool, now time.Time) {
	switch {
	case st.Price == 0:
		st.URL = s.Users.AvatarBase + key
	case owner || st.Unlocked:
		st.URL = s.storyLink(st.ID, now)
		st.Preview = ""
	default:
		st.Locked = true
	}
}

// storyLink is the signed path that serves a paid story's photo.
func (s *Service) storyLink(id string, now time.Time) string {
	exp := now.Truncate(mediaLinkStep).Add(mediaLinkTTL).Unix()
	return fmt.Sprintf("/v1/story-media/%s?exp=%d&sig=%s", id, exp, s.storySig(id, exp))
}

func (s *Service) storySig(id string, exp int64) string {
	return s.mediaSigOf(fmt.Sprintf("story:%s:%d", id, exp))
}

// validStoryLink reports whether sig signs story id until exp, and exp is ahead.
func (s *Service) validStoryLink(id string, exp int64, sig string, now time.Time) bool {
	return len(s.MediaSecret) > 0 && now.Unix() <= exp &&
		hmac.Equal([]byte(sig), []byte(s.storySig(id, exp)))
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
		       (SELECT count(*) FROM story_views v WHERE v.story_id=st.id),
		       st.price, st.preview,
		       EXISTS (SELECT 1 FROM story_unlocks u WHERE u.story_id=st.id AND u.user_id=$2),
		       (SELECT count(*) FROM story_unlocks u WHERE u.story_id=st.id),
		       (SELECT coalesce(sum(net), 0) FROM story_unlocks u WHERE u.story_id=st.id)::bigint
		FROM stories st WHERE st.user_id=$1 AND st.expires_at > now()
		ORDER BY st.created_at`, owner, viewer)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Story{}
	now := time.Now()
	for rows.Next() {
		var st Story
		var key string
		var views, buyers int
		var earned int64
		if err := rows.Scan(&st.ID, &key, &st.CreatedAt, &st.ExpiresAt, &st.Seen, &views,
			&st.Price, &st.Preview, &st.Unlocked, &buyers, &earned); err != nil {
			return nil, err
		}
		mine := viewer == owner
		s.viewStory(&st, key, mine, now)
		if mine {
			st.Seen, st.Views = true, &views
			if st.Price > 0 {
				st.Buyers, st.Earned = &buyers, &earned
			}
		}
		out = append(out, st)
	}
	return out, rows.Err()
}

// AddStory records an uploaded photo as a new story of uid. price 0 = free;
// preview is the blurred hint shown on a paid one.
func (s *Service) AddStory(ctx context.Context, uid, key string, price int64, preview string) (*Story, error) {
	var n int
	if err := s.Pool.QueryRow(ctx, `SELECT count(*) FROM stories WHERE user_id=$1 AND expires_at > now()`, uid).
		Scan(&n); err != nil {
		return nil, err
	}
	if n >= MaxStories {
		return nil, ErrTooManyStories
	}
	if price == 0 {
		preview = ""
	}
	st := &Story{Seen: true, Views: new(int), Price: price}
	err := s.Pool.QueryRow(ctx, `
		INSERT INTO stories (user_id, image_key, expires_at, price, preview)
		VALUES ($1, $2, now() + make_interval(secs => $3), $4, $5)
		RETURNING id, created_at, expires_at`, uid, key, StoryTTL.Seconds(), price, preview).
		Scan(&st.ID, &st.CreatedAt, &st.ExpiresAt)
	if err != nil {
		return nil, err
	}
	s.viewStory(st, key, true, time.Now())
	if price > 0 {
		st.Buyers, st.Earned = new(int), new(int64)
	}
	return st, nil
}

// UnlockStory: viewer pays to open someone's paid story. Paying twice
// charges once. Returns the story, opened, and the payment (nil when it was
// already paid for).
func (s *Service) UnlockStory(ctx context.Context, viewer, id string) (*Story, *wallet.Unlock, error) {
	if s.Paid == nil {
		return nil, nil, wallet.ErrDisabled
	}
	var owner, key string
	st := Story{ID: id}
	err := s.Pool.QueryRow(ctx, `
		SELECT user_id, image_key, created_at, expires_at, price FROM stories
		WHERE id=$1 AND expires_at > now()`, id).
		Scan(&owner, &key, &st.CreatedAt, &st.ExpiresAt, &st.Price)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil, ErrStoryNotFound
	}
	if err != nil {
		return nil, nil, err
	}
	if owner == viewer || st.Price <= 0 {
		return nil, nil, ErrNotPaidMedia
	}
	if ok, err := s.canSee(ctx, viewer, owner); err != nil {
		return nil, nil, err
	} else if !ok {
		return nil, nil, ErrStoryNotFound
	}
	u, err := s.Paid.UnlockStory(ctx, viewer, owner, id, st.Price)
	switch {
	case errors.Is(err, wallet.ErrAlreadyUnlocked):
		u = nil
	case err != nil:
		return nil, nil, err
	default:
		s.Notify.Send(owner, map[string]any{
			"type": "story.unlocked", "story_id": id, "user_id": viewer, "price": u.Price, "net": u.Net,
		})
	}
	st.Unlocked, st.Seen = true, true
	s.viewStory(&st, key, false, time.Now())
	return &st, u, nil
}

// storyObject is the stored key of a live story's photo.
func (s *Service) storyObject(ctx context.Context, id string) (string, error) {
	var key string
	err := s.Pool.QueryRow(ctx, `SELECT image_key FROM stories WHERE id=$1 AND expires_at > now()`, id).Scan(&key)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrStoryNotFound
	}
	return key, err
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
	Svc     *Service
	Store   *storage.Store // nil = photos disabled
	Uploads *live.Value[appcfg.Uploads]
}

func (h *StoryHandler) fail(w http.ResponseWriter, r *http.Request, err error) {
	switch {
	case errors.Is(err, ErrTooManyStories):
		httpx.Error(w, http.StatusConflict, "too_many_stories", "delete a story first")
	case errors.Is(err, ErrStoryNotFound):
		httpx.Error(w, http.StatusNotFound, "story_not_found", "story not found")
	case errors.Is(err, ErrNotPaidMedia):
		httpx.Error(w, http.StatusBadRequest, "not_paid_media", "this story has nothing to pay for")
	case errors.Is(err, ErrBadPrice):
		httpx.Error(w, http.StatusBadRequest, "bad_price", "that price can't be used")
	case errors.Is(err, wallet.ErrDisabled):
		httpx.Error(w, http.StatusServiceUnavailable, "paid_media_disabled", "paid media is off")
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

// Add: POST /v1/me/stories, multipart field "file" (JPEG/PNG/WebP), and
// optional form value price (0 = free; else one of the paid-media prices).
func (h *StoryHandler) Add(w http.ResponseWriter, r *http.Request) {
	if h.Store == nil {
		httpx.Error(w, http.StatusServiceUnavailable, "storage_disabled", "photos are not enabled")
		return
	}
	uid := httpx.UserID(r.Context())
	data, ct, ext, ok := user.ReadImage(w, r, h.Uploads.Get().MaxAvatarBytes)
	if !ok {
		return
	}
	price, _ := strconv.ParseInt(r.FormValue("price"), 10, 64)
	if price != 0 && (h.Svc.Paid == nil || !h.Svc.Paid.MediaPriceAllowed(price)) {
		h.fail(w, r, ErrBadPrice)
		return
	}
	preview := ""
	if price > 0 {
		preview = photoPreview(data)
	}
	key, err := h.Store.PutImage(r.Context(), "stories", uid, data, ct, ext)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	st, err := h.Svc.AddStory(r.Context(), uid, key, price, preview)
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

// Unlock: POST /v1/stories/{id}/unlock: pay to open a paid story. Returns the
// story, now with its link, and my balance.
func (h *StoryHandler) Unlock(w http.ResponseWriter, r *http.Request) {
	st, u, err := h.Svc.UnlockStory(r.Context(), httpx.UserID(r.Context()), chi.URLParam(r, "id"))
	if err != nil {
		h.fail(w, r, err)
		return
	}
	out := map[string]any{"story": st}
	if u != nil {
		out["balance"] = u.Balance
	}
	httpx.JSON(w, http.StatusOK, out)
}

// Serve: GET /v1/story-media/{id}?exp=&sig= serves a paid story's photo. No
// login: the signed link is the permission, and only the owner and viewers
// who paid are given one.
func (h *StoryHandler) Serve(w http.ResponseWriter, r *http.Request) {
	id := chi.URLParam(r, "id")
	exp, err := strconv.ParseInt(r.URL.Query().Get("exp"), 10, 64)
	if err != nil || !h.Svc.validStoryLink(id, exp, r.URL.Query().Get("sig"), time.Now()) {
		httpx.Error(w, http.StatusForbidden, "link_expired", "this link has expired")
		return
	}
	if h.Store == nil {
		httpx.Error(w, http.StatusServiceUnavailable, "storage_disabled", "photos are not enabled")
		return
	}
	key, err := h.Svc.storyObject(r.Context(), id)
	if err != nil {
		h.fail(w, r, err)
		return
	}
	obj, err := h.Store.Get(r.Context(), key)
	if err != nil {
		slog.Warn("open story photo", "story", id, "err", err)
		httpx.Error(w, http.StatusNotFound, "story_not_found", "story not found")
		return
	}
	defer obj.Close()
	w.Header().Set("Content-Type", obj.ContentType)
	w.Header().Set("Cache-Control", "private, max-age=3600")
	http.ServeContent(w, r, "", obj.Modified, obj)
}
