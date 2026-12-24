package wallet

import "testing"

func TestSplit(t *testing.T) {
	for _, c := range []struct{ price, bps, net, cut int64 }{
		// The receiver's share is rounded down to whole coins (50 paise).
		{49900, 3000, 34900, 15000}, // 349.3 → 349 rupees' worth: 698 coins
		{10000, 3000, 7000, 3000},   // 200 coins → 140
		{100, 3000, 50, 50},         // 2 coins → 1.4 → 1
		{1000, 0, 1000, 0},
		{1000, 10000, 0, 1000},
		{999, 3333, 650, 349},
	} {
		if net, cut := Split(c.price, c.bps); net != c.net || cut != c.cut || net+cut != c.price || net%PaisePerCoin != 0 {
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
	last := "0"
	if sig[len(sig)-1] == '0' {
		last = "1"
	}
	if d.Verify(ref, pay, sig[:len(sig)-1]+last) || d.Verify("other", pay, sig) {
		t.Fatal("forged signature accepted")
	}
	if (Dummy{Secret: []byte("x")}).Verify(ref, pay, sig) {
		t.Fatal("signature from another secret accepted")
	}
}
