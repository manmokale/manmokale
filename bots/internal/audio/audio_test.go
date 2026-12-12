package audio

import (
	"math"
	"testing"
)

func TestMulawRoundTrip(t *testing.T) {
	for _, s := range []int16{0, 1, -1, 100, -100, 1000, -1000, 8000, -8000, 32000, -32000, 32767, -32768} {
		got := MulawDecode(MulawEncode([]int16{s}))[0]
		// µ-law keeps ~3% relative precision (plus a small absolute step near 0).
		if d := math.Abs(float64(got) - float64(s)); d > math.Abs(float64(s))*0.04+16 && !(s < -32635 || s > 32635) {
			t.Errorf("%d -> %d", s, got)
		}
	}
}

func tone(n, rate int, freq, amp float64) []int16 {
	out := make([]int16, n)
	for i := range out {
		out[i] = int16(amp * math.Sin(2*math.Pi*freq*float64(i)/float64(rate)))
	}
	return out
}

func TestWAVRoundTripAndResample(t *testing.T) {
	in := tone(16000, 16000, 440, 10000)
	pcm, rate, err := ParseWAV(WAV(in, 16000))
	if err != nil || rate != 16000 || len(pcm) != len(in) || pcm[123] != in[123] {
		t.Fatalf("wav round trip: err=%v rate=%d len=%d", err, rate, len(pcm))
	}
	down := Resample(pcm, 16000, 8000)
	if len(down) != 8000 {
		t.Fatalf("resample length %d", len(down))
	}
	if r := RMS(down); r < 6000 || r > 8000 { // 10000/√2 ≈ 7071
		t.Fatalf("resampled tone RMS %.0f", r)
	}
}

func TestVADFindsUtterance(t *testing.T) {
	v := NewVAD(500, 600, 300)
	quiet := make([]int16, Rate) // 1 s silence
	speech := tone(Rate, Rate, 300, 6000)
	var got [][]int16
	for _, chunk := range [][]int16{quiet, speech, quiet, quiet} {
		for i := 0; i < len(chunk); i += 160 {
			got = append(got, v.Push(chunk[i:i+160])...)
		}
	}
	if len(got) != 1 {
		t.Fatalf("want 1 utterance, got %d", len(got))
	}
	if ms := len(got[0]) * 1000 / Rate; ms < 1000 || ms > 2000 {
		t.Fatalf("utterance length %d ms", ms)
	}
	// A click is not speech.
	v2 := NewVAD(500, 600, 300)
	click := append(append([]int16{}, quiet...), tone(320, Rate, 300, 8000)...)
	click = append(click, quiet...)
	n := 0
	for i := 0; i+160 <= len(click); i += 160 {
		n += len(v2.Push(click[i : i+160]))
	}
	if n != 0 {
		t.Fatalf("click detected as speech")
	}
}
