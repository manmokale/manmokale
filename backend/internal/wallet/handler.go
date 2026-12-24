package wallet

import (
	"crypto/subtle"
	"errors"
	"net/http"
	"strconv"
	"strings"

	"github.com/go-chi/chi/v5"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

type Handler struct {
	Svc    *Service
	Ledger *billing.Ledger
}

// Get returns both wallets (deposit: balance; earnings), top-up options,
// gift catalog, recent history and withdrawals.
func (h *Handler) Get(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	uid := httpx.UserID(ctx)
	bal, earnings, err := h.Ledger.Balances(ctx, uid)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	hist, err := h.Svc.History(ctx, uid, 50)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	payouts, err := h.Svc.Payouts(ctx, uid, 20)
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
		"enabled": c.Enabled, "balance": bal, "earnings": earnings, "currency": c.Currency,
		"paise_per_coin": PaisePerCoin,
		"topup_amounts": c.TopupAmounts, "min_topup": c.MinTopup, "max_topup": c.MaxTopup,
		"provider": provider, "test_mode": provider == "dummy",
		"gifts_enabled": c.Enabled && c.Gifts.Enabled, "gifts": gifts,
		"platform_cut_bps": c.Gifts.PlatformCutBps,
		"talk": map[string]any{"enabled": c.Enabled && c.Talk.Enabled, "rates": c.Talk.Rates,
			"video_rates":      c.Talk.VideoRates,
			"platform_cut_bps": c.Talk.PlatformCutBps},
		"media": map[string]any{"enabled": c.Enabled && c.Media.Enabled, "prices": c.Media.Prices,
			"platform_cut_bps": c.Media.PlatformCutBps},
		"payouts": map[string]any{"enabled": c.Enabled && c.Payouts.Enabled, "min_amount": c.Payouts.MinAmount,
			"list": payouts},
		"history": hist,
	})
}

// RequestPayout withdraws from the earnings wallet to a UPI id.
func (h *Handler) RequestPayout(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Amount int64  `json:"amount"`
		UPI    string `json:"upi_id"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	p, left, err := h.Svc.RequestPayout(r.Context(), httpx.UserID(r.Context()), req.Amount, req.UPI)
	if h.payoutError(w, r, err) {
		return
	}
	httpx.JSON(w, http.StatusCreated, map[string]any{"payout": p, "earnings": left})
}

// CancelPayout takes back a withdrawal not yet started on.
func (h *Handler) CancelPayout(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(chi.URLParam(r, "id"), 10, 64)
	if err != nil {
		httpx.Error(w, http.StatusNotFound, "payout_not_found", "no such withdrawal")
		return
	}
	left, err := h.Svc.CancelPayout(r.Context(), httpx.UserID(r.Context()), id)
	if h.payoutError(w, r, err) {
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"earnings": left})
}

// AdminOnly guards the admin API with the configured bearer token; with no
// token configured the admin API doesn't exist.
func (h *Handler) AdminOnly(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		want := h.Svc.Cfg.Payouts.AdminToken
		got, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if want == "" || !ok || subtle.ConstantTimeCompare([]byte(got), []byte(want)) != 1 {
			httpx.Error(w, http.StatusNotFound, "not_found", "not found")
			return
		}
		next.ServeHTTP(w, r)
	})
}

// AdminPayouts lists withdrawals to pay: ?status=requested|processing|paid|failed|cancelled
// (default: requested and processing), oldest first.
func (h *Handler) AdminPayouts(w http.ResponseWriter, r *http.Request) {
	ps, err := h.Svc.OpenPayouts(r.Context(), r.URL.Query().Get("status"), 500)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"payouts": ps})
}

// AdminSetPayout marks a withdrawal processing, paid (reference = the
// transfer's UTR) or failed (note = why; the money returns to the user).
func (h *Handler) AdminSetPayout(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(chi.URLParam(r, "id"), 10, 64)
	if err != nil {
		httpx.Error(w, http.StatusNotFound, "payout_not_found", "no such withdrawal")
		return
	}
	var req struct {
		Status    string `json:"status"`
		Reference string `json:"reference"`
		Note      string `json:"note"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	if req.Status == "paid" && strings.TrimSpace(req.Reference) == "" {
		httpx.Error(w, http.StatusBadRequest, "reference_required", "give the transfer's reference")
		return
	}
	p, err := h.Svc.SetPayoutStatus(r.Context(), id, req.Status, req.Reference, req.Note)
	if h.payoutError(w, r, err) {
		return
	}
	httpx.JSON(w, http.StatusOK, p)
}

// payoutError writes err, if any, and says whether it did.
func (h *Handler) payoutError(w http.ResponseWriter, r *http.Request, err error) bool {
	switch {
	case err == nil:
		return false
	case errors.Is(err, ErrDisabled):
		httpx.Error(w, http.StatusServiceUnavailable, "payouts_disabled", "withdrawals are not enabled")
	case errors.Is(err, ErrBadUPI):
		httpx.Error(w, http.StatusBadRequest, "bad_upi_id", "not a UPI id")
	case errors.Is(err, ErrBadAmount):
		httpx.Error(w, http.StatusBadRequest, "bad_amount", "below the minimum withdrawal")
	case errors.Is(err, ErrInsufficientFunds):
		httpx.Error(w, http.StatusPaymentRequired, "insufficient_earnings", "not enough earnings")
	case errors.Is(err, ErrPayoutNotFound):
		httpx.Error(w, http.StatusNotFound, "payout_not_found", "no such withdrawal")
	case errors.Is(err, ErrPayoutFinalized):
		httpx.Error(w, http.StatusConflict, "payout_finalized", "this withdrawal can no longer change")
	case errors.Is(err, ErrBadStatus):
		httpx.Error(w, http.StatusBadRequest, "bad_status", "status must be processing, paid or failed")
	default:
		httpx.Internal(w, r, err)
	}
	return true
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
