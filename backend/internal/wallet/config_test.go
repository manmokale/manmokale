package wallet

import "testing"

func TestSplit(t *testing.T) {
	for _, c := range []struct{ price, bps, net, cut int64 }{
		{49900, 3000, 34930, 14970},
		{1000, 0, 1000, 0},
		{1000, 10000, 0, 1000},
		{999, 3333, 667, 332},
	} {
		if net, cut := Split(c.price, c.bps); net != c.net || cut != c.cut || net+cut != c.price {
			t.Errorf("Split(%d,%d) = %d,%d want %d,%d", c.price, c.bps, net, cut, c.net, c.cut)
		}
	}
}

func TestDummySignature(t *testing.T) {
	d := Dummy{Secret: []byte("s")}
	ref, _, _ := d.CreateOrder(100, "INR")
	pay, sig := d.Charge(ref)
	if !d.Verify(ref, pay, sig) {
		t.Fatal("valid signature rejected")
	}
	if d.Verify(ref, pay, sig[:len(sig)-1]+"0") || d.Verify("other", pay, sig) {
		t.Fatal("forged signature accepted")
	}
	if (Dummy{Secret: []byte("x")}).Verify(ref, pay, sig) {
		t.Fatal("signature from another secret accepted")
	}
}
