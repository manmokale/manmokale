package user

import (
	"errors"
	"github.com/pavanyewale/manmokale/backend/internal/appcfg"
	"github.com/pavanyewale/manmokale/backend/internal/live"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/i18n"
	"github.com/pavanyewale/manmokale/backend/internal/places"
	"github.com/pavanyewale/manmokale/backend/internal/storage"
	"github.com/pavanyewale/manmokale/backend/internal/topics"
)

type Handler struct {
	Repo    *Repo
	Catalog *i18n.Catalog
	Billing *live.Value[billing.Config]
	Ledger  *billing.Ledger
	Store   *storage.Store // nil = profile pictures disabled
	// Users and Uploads: live settings (admins change them).
	Users   *live.Value[appcfg.Users]
	Uploads *live.Value[appcfg.Uploads]
	// Allowed reports whether a per-minute rate may be chosen (nil = only free).
	RateAllowed func(rate int64) bool
	// The same for the video rate.
	VideoRateAllowed func(rate int64) bool
	// Topics people may pick, and how many.
	Topics *live.Value[topics.Config]
}

// GuessCity: GET /v1/me/city-guess: the city nearest the location I shared,
// to fill in the profile form. {"city": null} when there's none to go on.
func (h *Handler) GuessCity(w http.ResponseWriter, r *http.Request) {
	lat, lng, err := h.Repo.Coords(r.Context(), httpx.UserID(r.Context()))
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	var place *places.Place
	if lat != nil && lng != nil && h.Repo.Places != nil {
		if c := h.Repo.Places.Nearest(*lat, *lng, 75); c != nil {
			place = h.Repo.Places.Place(c.ID)
		}
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"city": place})
}

// UpdateTopics: PUT /v1/me/topics {topics: [ids]}; an empty list clears them.
func (h *Handler) UpdateTopics(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Topics []string `json:"topics"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	ids, err := h.Topics.Get().Clean(req.Topics)
	if err != nil {
		httpx.Error(w, http.StatusBadRequest, "invalid_topics", "pick up to the allowed number of listed topics")
		return
	}
	if err := h.Repo.SetTopics(r.Context(), httpx.UserID(r.Context()), ids); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	h.GetMe(w, r)
}

// MaxBioRunes caps the intro shown on a public profile.
const MaxBioRunes = 200

// UpdateTalk: PUT /v1/me/talk {public_profile, rate_per_minute, bio,
// video_calls?, video_rate_per_minute?}.
func (h *Handler) UpdateTalk(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Public     bool   `json:"public_profile"`
		Rate       int64  `json:"rate_per_minute"`
		Bio        string `json:"bio"`
		VideoCalls *bool  `json:"video_calls"`
		VideoRate  *int64 `json:"video_rate_per_minute"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	req.Bio = strings.TrimSpace(req.Bio)
	switch {
	case req.Rate != 0 && (h.RateAllowed == nil || !h.RateAllowed(req.Rate)):
		httpx.Error(w, http.StatusBadRequest, "invalid_rate", "pick one of the offered rates")
		return
	case req.VideoRate != nil && *req.VideoRate != 0 &&
		(h.VideoRateAllowed == nil || !h.VideoRateAllowed(*req.VideoRate)):
		httpx.Error(w, http.StatusBadRequest, "invalid_rate", "pick one of the offered rates")
		return
	case utf8.RuneCountInString(req.Bio) > MaxBioRunes:
		httpx.Error(w, http.StatusBadRequest, "invalid_bio", "intro is too long")
		return
	}
	uid := httpx.UserID(r.Context())
	if req.Public {
		// Only a finished profile can be listed.
		p, err := h.Repo.Profile(r.Context(), uid)
		if err != nil {
			httpx.Internal(w, r, err)
			return
		}
		if !p.ProfileComplete {
			httpx.Error(w, http.StatusBadRequest, "profile_incomplete", "finish your profile first")
			return
		}
	}
	if err := h.Repo.SetTalk(r.Context(), uid, Talk{Public: req.Public, Rate: req.Rate, Bio: req.Bio,
		VideoCalls: req.VideoCalls, VideoRate: req.VideoRate}); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	h.GetMe(w, r)
}

func (h *Handler) GetMe(w http.ResponseWriter, r *http.Request) {
	p, err := h.Repo.Profile(r.Context(), httpx.UserID(r.Context()))
	if errors.Is(err, ErrNotFound) {
		httpx.Error(w, http.StatusNotFound, "not_found", "user not found")
		return
	}
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, p)
}

// AcceptTerms: POST /v1/me/terms {version}: I accept the current terms.
// An older version (the terms changed meanwhile) is refused: show them again.
func (h *Handler) AcceptTerms(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Version int `json:"version"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	if req.Version != h.Repo.TermsVersion() {
		httpx.Error(w, http.StatusConflict, "terms_outdated", "the terms have changed: read them again")
		return
	}
	uid := httpx.UserID(r.Context())
	if err := h.Repo.AcceptTerms(r.Context(), uid, req.Version); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	p, err := h.Repo.Profile(r.Context(), uid)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, p)
}

func (h *Handler) UpdateMe(w http.ResponseWriter, r *http.Request) {
	var req struct {
		DisplayName string   `json:"display_name"`
		Gender      string   `json:"gender"`
		BirthYear   int      `json:"birth_year"`
		UILanguage  string   `json:"ui_language"`
		Languages   []string `json:"languages"`
		// A city id from /v1/places/cities; left out keeps the city.
		CityID *int `json:"city_id"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	req.DisplayName = strings.TrimSpace(req.DisplayName)
	switch {
	case req.DisplayName == "" || utf8.RuneCountInString(req.DisplayName) > 30:
		httpx.Error(w, http.StatusBadRequest, "invalid_name", "name must be 1-30 characters")
		return
	case req.Gender != "male" && req.Gender != "female" && req.Gender != "other":
		httpx.Error(w, http.StatusBadRequest, "invalid_gender", "gender must be male, female or other")
		return
	case req.BirthYear < 1900 || time.Now().Year()-req.BirthYear < h.Users.Get().MinAge:
		httpx.Error(w, http.StatusBadRequest, "age_error", "too young")
		return
	case len(req.Languages) == 0 || len(req.Languages) > 5:
		httpx.Error(w, http.StatusBadRequest, "invalid_languages", "pick 1-5 languages")
		return
	}
	seen := map[string]bool{}
	langs := req.Languages[:0]
	for _, l := range req.Languages {
		if !h.Catalog.IsTalkLanguage(l) {
			httpx.Error(w, http.StatusBadRequest, "invalid_languages", "unknown language "+l)
			return
		}
		if !seen[l] {
			seen[l] = true
			langs = append(langs, l)
		}
	}
	if req.CityID != nil && h.Repo.Places.Place(*req.CityID) == nil {
		httpx.Error(w, http.StatusBadRequest, "invalid_city", "pick a city from the list")
		return
	}
	if !h.Catalog.IsUILanguage(req.UILanguage) {
		req.UILanguage = "en"
	}
	uid := httpx.UserID(r.Context())
	if err := h.Repo.UpdateProfile(r.Context(), uid, ProfileUpdate{
		DisplayName: req.DisplayName, Gender: req.Gender, BirthYear: req.BirthYear,
		UILanguage: req.UILanguage, Languages: langs, CityID: req.CityID,
	}); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	h.GetMe(w, r)
}

func (h *Handler) UpdateLocation(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Lat float64 `json:"lat"`
		Lng float64 `json:"lng"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	if req.Lat < -90 || req.Lat > 90 || req.Lng < -180 || req.Lng > 180 {
		httpx.Error(w, http.StatusBadRequest, "invalid_location", "invalid coordinates")
		return
	}
	if err := h.Repo.UpdateLocation(r.Context(), httpx.UserID(r.Context()), req.Lat, req.Lng, h.Users.Get().LocationPrecisionDecimals); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// GetStats returns talk totals, progress towards earning, and the wallet.
func (h *Handler) GetStats(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	uid := httpx.UserID(ctx)
	p, err := h.Repo.Profile(ctx, uid)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	s, err := h.Repo.Stats(ctx, uid)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	bal, earnings, err := h.Ledger.Balances(ctx, uid)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	received, earned, err := h.Repo.GiftTotals(ctx, uid)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	talkMinutes, talkEarned, err := h.Repo.TalkTotals(ctx, uid)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	resp := map[string]any{
		"stats": s,
		"gifts": map[string]any{"received": received, "earned": earned},
		"talk":  map[string]any{"minutes": talkMinutes, "earned": talkEarned},
		"wallet": map[string]any{
			"enabled":  h.Billing.Get().Enabled,
			"balance":  bal,
			"earnings": earnings,
			"currency": h.Billing.Get().Currency,
		},
	}
	if h.Billing.Get().IsEarner(p.Gender) {
		resp["earner"] = map[string]any{
			"eligible":               s.EarnerEligibleAt != nil,
			"required_total_seconds": h.Billing.Get().Eligibility.MinTotalTalkSeconds,
			"required_long_calls":    h.Billing.Get().Eligibility.MinLongCalls,
			"long_call_seconds":      h.Billing.Get().LongCallSeconds,
			"payouts_enabled":        h.Billing.Get().Enabled,
		}
	}
	httpx.JSON(w, http.StatusOK, resp)
}
