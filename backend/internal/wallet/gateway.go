package wallet

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
)

// Gateway is a payment provider. The flow mirrors Razorpay's: the server
// creates an order, the app opens the provider's checkout with it, the
// provider returns a payment id and a signature over (order, payment) that
// only the server can verify. A webhook from the provider confirms the same
// payment; either path credits the wallet once.
type Gateway interface {
	Name() string
	// CreateOrder registers an order with the provider and returns its id
	// plus whatever the app's checkout needs.
	CreateOrder(amount int64, currency string) (ref string, checkout map[string]any, err error)
	// Verify checks a payment signature for an order.
	Verify(ref, paymentID, signature string) bool
}

// Dummy is a stand-in gateway for testing: no real money moves. Its "charge"
// step (normally done by the provider's own servers after the user pays)
// is exposed by the API only while the dummy provider is configured.
type Dummy struct{ Secret []byte }

func (Dummy) Name() string { return "dummy" }

func (d Dummy) CreateOrder(amount int64, currency string) (string, map[string]any, error) {
	ref := "dummy_order_" + randHex(10)
	return ref, map[string]any{"provider": "dummy", "order_ref": ref, "test_mode": true}, nil
}

func (d Dummy) Verify(ref, paymentID, signature string) bool {
	want := d.sign(ref, paymentID)
	return hmac.Equal([]byte(want), []byte(signature))
}

// Charge simulates the user completing payment at the provider.
func (d Dummy) Charge(ref string) (paymentID, signature string) {
	paymentID = "dummy_pay_" + randHex(10)
	return paymentID, d.sign(ref, paymentID)
}

func (d Dummy) sign(ref, paymentID string) string {
	m := hmac.New(sha256.New, d.Secret)
	m.Write([]byte(ref + "|" + paymentID))
	return hex.EncodeToString(m.Sum(nil))
}

func randHex(n int) string {
	b := make([]byte, n)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

var randRead = rand.Read
