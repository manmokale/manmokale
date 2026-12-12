// Package audio has the small DSP a voice bot needs: G.711 µ-law (the codec
// used on the WebRTC link, so no cgo/libopus), WAV in/out and resampling.
package audio

import (
	"bytes"
	"encoding/binary"
	"errors"
	"math"
)

// Rate is the WebRTC link rate (PCMU is 8 kHz mono).
const Rate = 8000

// MulawEncode converts linear PCM16 to G.711 µ-law.
func MulawEncode(pcm []int16) []byte {
	out := make([]byte, len(pcm))
	for i, s := range pcm {
		out[i] = mulawByte(s)
	}
	return out
}

// MulawDecode converts G.711 µ-law to linear PCM16.
func MulawDecode(b []byte) []int16 {
	out := make([]int16, len(b))
	for i, u := range b {
		out[i] = mulawSample(u)
	}
	return out
}

func mulawByte(s int16) byte {
	const bias, clip = 0x84, 32635
	v, sign := int(s), byte(0)
	if v < 0 {
		v, sign = -v, 0x80
	}
	if v > clip {
		v = clip
	}
	v += bias
	exp := 7
	for mask := 0x4000; v&mask == 0 && exp > 0; mask >>= 1 {
		exp--
	}
	mant := (v >> (exp + 3)) & 0x0F
	return ^(sign | byte(exp<<4) | byte(mant))
}

func mulawSample(u byte) int16 {
	u = ^u
	exp := int(u>>4) & 7
	v := ((int(u&0x0F) << 3) + 0x84) << exp
	v -= 0x84
	if u&0x80 != 0 {
		return int16(-v)
	}
	return int16(v)
}

// Resample converts mono PCM16 between sample rates (linear interpolation:
// fine for speech going to STT or onto an 8 kHz phone link).
func Resample(in []int16, from, to int) []int16 {
	if from == to || len(in) == 0 {
		return in
	}
	n := int(int64(len(in)) * int64(to) / int64(from))
	out := make([]int16, n)
	step := float64(from) / float64(to)
	for i := range out {
		pos := float64(i) * step
		j := int(pos)
		frac := pos - float64(j)
		a := float64(in[min(j, len(in)-1)])
		b := float64(in[min(j+1, len(in)-1)])
		out[i] = int16(a + (b-a)*frac)
	}
	// Downsampling a lot: a crude low-pass is better than aliasing hiss.
	if to < from && from/to >= 2 {
		smooth(out)
	}
	return out
}

func smooth(s []int16) {
	prev := int32(0)
	for i, v := range s {
		cur := int32(v)
		s[i] = int16((prev + 2*cur + int32(s[min(i+1, len(s)-1)])) / 4)
		prev = cur
	}
}

// RMS of a frame on the int16 scale.
func RMS(s []int16) float64 {
	if len(s) == 0 {
		return 0
	}
	var sum float64
	for _, v := range s {
		f := float64(v)
		sum += f * f
	}
	return math.Sqrt(sum / float64(len(s)))
}

// ParseWAV decodes a PCM16 or float32 WAV to mono PCM16.
func ParseWAV(b []byte) ([]int16, int, error) {
	if len(b) < 12 || string(b[0:4]) != "RIFF" || string(b[8:12]) != "WAVE" {
		return nil, 0, errors.New("not a WAV file")
	}
	var format, channels, bits uint16
	var rate uint32
	p := 12
	for p+8 <= len(b) {
		id := string(b[p : p+4])
		size := int(binary.LittleEndian.Uint32(b[p+4 : p+8]))
		body := b[p+8:]
		// Streamed WAVs (piper, some servers) leave the data size at 0 or max.
		if size > len(body) || (id == "data" && size == 0) {
			size = len(body)
		}
		body = body[:size]
		switch id {
		case "fmt ":
			if len(body) < 16 {
				return nil, 0, errors.New("bad fmt chunk")
			}
			format = binary.LittleEndian.Uint16(body[0:2])
			channels = binary.LittleEndian.Uint16(body[2:4])
			rate = binary.LittleEndian.Uint32(body[4:8])
			bits = binary.LittleEndian.Uint16(body[14:16])
			if format == 0xFFFE && len(body) >= 26 { // WAVE_FORMAT_EXTENSIBLE
				format = binary.LittleEndian.Uint16(body[24:26])
			}
		case "data":
			if channels == 0 {
				return nil, 0, errors.New("data before fmt")
			}
			pcm, err := decode(body, format, bits, int(channels))
			return pcm, int(rate), err
		}
		p += 8 + size + size%2
	}
	return nil, 0, errors.New("no data chunk")
}

func decode(d []byte, format, bits uint16, ch int) ([]int16, error) {
	var mono []int16
	switch {
	case format == 1 && bits == 16:
		n := len(d) / 2 / ch
		mono = make([]int16, n)
		for i := 0; i < n; i++ {
			var sum int
			for c := 0; c < ch; c++ {
				sum += int(int16(binary.LittleEndian.Uint16(d[(i*ch+c)*2:])))
			}
			mono[i] = int16(sum / ch)
		}
	case format == 3 && bits == 32:
		n := len(d) / 4 / ch
		mono = make([]int16, n)
		for i := 0; i < n; i++ {
			var sum float64
			for c := 0; c < ch; c++ {
				sum += float64(math.Float32frombits(binary.LittleEndian.Uint32(d[(i*ch+c)*4:])))
			}
			v := sum / float64(ch) * 32767
			mono[i] = int16(math.Max(-32768, math.Min(32767, v)))
		}
	default:
		return nil, errors.New("unsupported WAV format (need PCM16 or float32)")
	}
	return mono, nil
}

// WAV encodes mono PCM16.
func WAV(pcm []int16, rate int) []byte {
	var buf bytes.Buffer
	data := len(pcm) * 2
	w := func(v any) { _ = binary.Write(&buf, binary.LittleEndian, v) }
	buf.WriteString("RIFF")
	w(uint32(36 + data))
	buf.WriteString("WAVEfmt ")
	w(uint32(16))
	w(uint16(1))
	w(uint16(1))
	w(uint32(rate))
	w(uint32(rate * 2))
	w(uint16(2))
	w(uint16(16))
	buf.WriteString("data")
	w(uint32(data))
	w(pcm)
	return buf.Bytes()
}
