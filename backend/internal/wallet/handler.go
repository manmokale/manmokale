package wallet

import (
	"errors"
	"net/http"

	"github.com/go-chi/chi/v5"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

type Handler struct {
	Svc    *Service
	Ledger *billing.Ledger
}

// Get returns the balance, top-up options, gift catalog and recent history.
func (h *Handler) Get(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	uid := httpx.UserID(ctx)
	bal, err := h.Ledger.Balance(ctx, uid)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	hist, err := h.Svc.History(ctx, uid, 50)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	c := h.Svc.Cfg
	provider := ""
	if h.Svc.Gateway != nil {
		provider = h.Svc.Gateway.Name()
	}
	gifts := []Gift{}
	if c.Gifts.Enabled {
		gifts = c.Gifts.Catalog
	}
	httpx.JSON(w, http.StatusOK, map[string]any{
		"enabled": c.Enabled, "balance": bal, "currency": c.Currency,
		"topup_amounts": c.TopupAmounts, "min_topup": c.MinTopup, "max_topup": c.MaxTopup,
		"provider": provider, "test_mode": provider == "dummy",
		"gifts_enabled": c.Enabled && c.Gifts.Enabled, "gifts": gifts,
		"platform_cut_bps": c.Gifts.PlatformCutBps,
		"talk": map[string]any{"enabled": c.Enabled && c.Talk.Enabled, "rates": c.Talk.Rates,
			"video_rates":      c.Talk.VideoRates,
			"platform_cut_bps": c.Talk.PlatformCutBps},
		"media": map[string]any{"enabled": c.Enabled && c.Media.Enabled, "prices": c.Media.Prices,
			"platform_cut_bps": c.Media.PlatformCutBps},
		"history": hist,
	})
}

// CreateOrder starts an "add money" payment.
func (h *Handler) CreateOrder(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Amount int64 `json:"amount"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	o, err := h.Svc.CreateOrder(r.Context(), httpx.UserID(r.Context()), req.Amount)
	switch {
	case errors.Is(err, ErrDisabled):
		httpx.Error(w, http.StatusServiceUnavailable, "wallet_disabled", "wallet is not enabled")
	case errors.Is(err, ErrBadAmount):
		httpx.Error(w, http.StatusBadRequest, "bad_amount", "amount out of range")
	case err != nil:
		httpx.Internal(w, r, err)
	default:
		httpx.JSON(w, http.StatusCreated, o)
	}
}

// Verify is the app's confirmation after checkout: the server checks the
// gateway's signature before crediting.
func (h *Handler) Verify(w http.ResponseWriter, r *http.Request) {
	var req struct {
		PaymentID string `json:"payment_id"`
		Signature string `json:"signature"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	ctx := r.Context()
	o, bal, err := h.Svc.Complete(ctx, httpx.UserID(ctx), chi.URLParam(r, "id"), req.PaymentID, req.Signature)
	h.writeComplete(w, r, o, bal, err)
}

// Cancel marks an order failed when the user backs out or the payment fails.
func (h *Handler) Cancel(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	if err := h.Svc.Fail(ctx, httpx.UserID(ctx), chi.URLParam(r, "id")); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// DummyCharge plays the payment provider: the user "pays" on the test
// checkout, the provider signs the payment, and (like a provider webhook)
// the wallet is credited right away. Only routed while the dummy gateway
// is configured.
func (h *Handler) DummyCharge(w http.ResponseWriter, r *http.Request) {
	d, ok := h.Svc.Dummy()
	if !ok {
		httpx.Error(w, http.StatusNotFound, "not_found", "dummy gateway is off")
		return
	}
	var req struct {
		OrderID string `json:"order_id"`
		Outcome string `json:"outcome"` // success | failure
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	ctx := r.Context()
	uid := httpx.UserID(ctx)
	ref, err := h.Svc.OrderRef(ctx, uid, req.OrderID)
	if errors.Is(err, ErrOrderNotFound) {
		httpx.Error(w, http.StatusNotFound, "order_not_found", "no such order")
		return
	} else if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	if req.Outcome != "success" {
		_ = h.Svc.Fail(ctx, uid, req.OrderID)
		httpx.Error(w, http.StatusPaymentRequired, "payment_failed", "payment declined (test)")
		return
	}
	paymentID, sig := d.Charge(ref)
	// Webhook equivalent: credit now, so the money lands even if the app
	// never comes back to confirm.
	if _, _, err := h.Svc.Complete(ctx, "", req.OrderID, paymentID, sig); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"payment_id": paymentID, "signature": sig})
}

func (h *Handler) writeComplete(w http.ResponseWriter, r *http.Request, o *Order, bal int64, err error) {
	switch {
	case errors.Is(err, ErrOrderNotFound):
		httpx.Error(w, http.StatusNotFound, "order_not_found", "no such order")
	case errors.Is(err, ErrBadSignature):
		httpx.Error(w, http.StatusBadRequest, "bad_signature", "payment could not be verified")
	case err != nil:
		httpx.Internal(w, r, err)
	default:
		httpx.JSON(w, http.StatusOK, map[string]any{"order": o, "balance": bal})
	}
}
