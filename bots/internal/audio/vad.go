package audio

// VAD cuts the incoming 8 kHz stream into utterances: speech followed by
// SilenceMs of quiet. Energy-based with an adaptive noise floor, which is
// enough because browsers already apply noise suppression.
type VAD struct {
	threshold   float64
	silenceMs   int
	minSpeechMs int
	maxMs       int

	noise   float64
	pend    []int16
	pre     [][]int16 // the moments before speech was confirmed
	cur     []int16
	in      bool
	onset   int // ms of consecutive loud frames before confirming speech
	speech  int
	silence int
}

const frameMs = 20
const frameLen = Rate * frameMs / 1000

func NewVAD(threshold float64, silenceMs, minSpeechMs int) *VAD {
	return &VAD{threshold: threshold, silenceMs: silenceMs, minSpeechMs: minSpeechMs, maxMs: 20000, noise: threshold / 3}
}

// InSpeech reports whether someone is talking right now (for barge-in).
func (v *VAD) InSpeech() bool { return v.in && v.silence < 200 }

// SpeechMs is how much speech the current utterance has so far.
func (v *VAD) SpeechMs() int { return v.speech }

// Push feeds samples and returns any utterances that just ended.
func (v *VAD) Push(s []int16) [][]int16 {
	v.pend = append(v.pend, s...)
	var out [][]int16
	for len(v.pend) >= frameLen {
		f := append([]int16(nil), v.pend[:frameLen]...)
		v.pend = v.pend[frameLen:]
		if u := v.frame(f); u != nil {
			out = append(out, u)
		}
	}
	return out
}

func (v *VAD) frame(f []int16) []int16 {
	e := RMS(f)
	limit := max(v.threshold, v.noise*2.5)
	loud := e > limit
	if !v.in {
		if !loud {
			v.noise = 0.95*v.noise + 0.05*e
			v.onset = 0
		} else {
			v.onset += frameMs
		}
		v.pre = append(v.pre, f)
		if len(v.pre) > 15 {
			v.pre = v.pre[1:]
		}
		if v.onset >= 60 {
			v.in, v.speech, v.silence = true, v.onset, 0
			for _, p := range v.pre {
				v.cur = append(v.cur, p...)
			}
			v.pre = nil
		}
		return nil
	}
	v.cur = append(v.cur, f...)
	if loud {
		v.speech += frameMs
		v.silence = 0
	} else {
		v.silence += frameMs
	}
	if v.silence < v.silenceMs && len(v.cur) < v.maxMs*Rate/1000 {
		return nil
	}
	u := v.cur
	ok := v.speech >= v.minSpeechMs
	v.cur, v.in, v.onset, v.speech, v.silence = nil, false, 0, 0, 0
	if !ok {
		return nil
	}
	return u
}
