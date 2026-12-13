package user

import (
	"errors"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/i18n"
	"github.com/pavanyewale/manmokale/backend/internal/storage"
)

type Handler struct {
	Repo             *Repo
	Catalog          *i18n.Catalog
	Billing          billing.Config
	Ledger           *billing.Ledger
	MinAge           int
	LocationDecimals int
	Store            *storage.Store // nil = profile pictures disabled
	MaxAvatarBytes   int64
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

func (h *Handler) UpdateMe(w http.ResponseWriter, r *http.Request) {
	var req struct {
		DisplayName string   `json:"display_name"`
		Gender      string   `json:"gender"`
		BirthYear   int      `json:"birth_year"`
		UILanguage  string   `json:"ui_language"`
		Languages   []string `json:"languages"`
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
	case req.BirthYear < 1900 || time.Now().Year()-req.BirthYear < h.MinAge:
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
	if !h.Catalog.IsUILanguage(req.UILanguage) {
		req.UILanguage = "en"
	}
	uid := httpx.UserID(r.Context())
	if err := h.Repo.UpdateProfile(r.Context(), uid, ProfileUpdate{
		DisplayName: req.DisplayName, Gender: req.Gender, BirthYear: req.BirthYear,
		UILanguage: req.UILanguage, Languages: langs,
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
	if err := h.Repo.UpdateLocation(r.Context(), httpx.UserID(r.Context()), req.Lat, req.Lng, h.LocationDecimals); err != nil {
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
	bal, err := h.Ledger.Balance(ctx, uid)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	received, earned, err := h.Repo.GiftTotals(ctx, uid)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	resp := map[string]any{
		"stats": s,
		"gifts": map[string]any{"received": received, "earned": earned},
		"wallet": map[string]any{
			"enabled":  h.Billing.Enabled,
			"balance":  bal,
			"currency": h.Billing.Currency,
		},
	}
	if h.Billing.IsEarner(p.Gender) {
		resp["earner"] = map[string]any{
			"eligible":               s.EarnerEligibleAt != nil,
			"required_total_seconds": h.Billing.Eligibility.MinTotalTalkSeconds,
			"required_long_calls":    h.Billing.Eligibility.MinLongCalls,
			"long_call_seconds":      h.Billing.LongCallSeconds,
			"payouts_enabled":        h.Billing.Enabled,
		}
	}
	httpx.JSON(w, http.StatusOK, resp)
}
