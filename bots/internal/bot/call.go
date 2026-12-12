package bot

import (
	"context"
	"log/slog"
	"strings"
	"sync"
	"time"

	"github.com/pavanyewale/manmokale/bots/internal/audio"
	"github.com/pavanyewale/manmokale/bots/internal/brain"
	"github.com/pavanyewale/manmokale/bots/internal/rtc"
)

var goodbyes = map[string]string{
	"en": "It was lovely talking to you. Take care, bye!",
	"hi": "आपसे बात करके बहुत अच्छा लगा। अपना ध्यान रखना, बाय!",
	"mr": "तुमच्याशी बोलून खूप छान वाटलं. काळजी घ्या, बाय!",
}

var stillThere = map[string]string{
	"en": "Hello? Are you still there?",
	"hi": "हैलो? क्या आप वहाँ हैं?",
	"mr": "हॅलो? तुम्ही आहात का?",
}

// Call is one conversation: WebRTC media plus the listen → think → speak loop.
type Call struct {
	id       string
	bot      *Bot
	peer     *rtc.Peer
	lang     string
	peerName string
	log      *slog.Logger

	ctx       context.Context
	cancel    context.CancelFunc
	startOnce sync.Once
	startCh   chan struct{}
}

type turn struct {
	user, reply string
}

func newCall(parent context.Context, b *Bot, m inbound) (*Call, error) {
	ctx, cancel := context.WithCancel(parent)
	c := &Call{
		id: m.CallID, bot: b, peerName: m.Peer.DisplayName,
		lang:    chooseLanguage(b.acct.Languages, m.CommonLanguages),
		log:     b.log.With("call", m.CallID[:8]),
		ctx:     ctx, cancel: cancel, startCh: make(chan struct{}),
	}
	peer, err := rtc.New(m.ICEServers, func(s rtc.Signal) {
		b.send(map[string]any{"type": "signal", "call_id": c.id, "data": s})
	})
	if err != nil {
		cancel()
		return nil, err
	}
	c.peer = peer
	go peer.Speaker.Run(ctx)
	go c.watchMedia()
	if m.Role == "caller" {
		if err := peer.Offer(); err != nil {
			c.close()
			return nil, err
		}
	}
	go c.talk()
	return c, nil
}

// started: the server's clock is running (call.started).
func (c *Call) started() { c.startOnce.Do(func() { close(c.startCh) }) }

func (c *Call) watchMedia() {
	select {
	case <-c.ctx.Done():
		return
	case <-c.peer.Closed():
		c.log.Warn("media failed before connecting")
		c.hangUp()
		return
	case <-c.peer.Connected():
	}
	c.log.Info("media connected", "language", c.lang)
	c.bot.send(map[string]any{"type": "call.connected", "call_id": c.id})
	// call.started normally follows at once; don't stay silent if it doesn't.
	select {
	case <-c.startCh:
	case <-time.After(2 * time.Second):
		c.started()
	case <-c.ctx.Done():
		return
	}
	select {
	case <-c.peer.Closed():
		c.log.Info("media closed")
		c.hangUp()
	case <-c.ctx.Done():
	}
}

func (c *Call) talk() {
	select {
	case <-c.startCh:
	case <-c.ctx.Done():
		return
	}
	cfg := c.bot.cfg
	acct := c.bot.acct
	sleep(c.ctx, 700*time.Millisecond) // let the other side's audio path settle

	history := []brain.Message{}
	open := opening(cfg, acct, c.lang)
	c.say(open)
	history = append(history, brain.Message{Role: "assistant", Content: open})

	vad := audio.NewVAD(cfg.Talk.VADThreshold, cfg.Talk.SilenceMs, cfg.Talk.MinSpeechMs)
	begin, lastHeard := time.Now(), time.Now()
	nudged := false
	peak := 0.0
	busy := false
	var pending [][]int16
	results := make(chan turn, 1)
	tick := time.NewTicker(time.Second)
	defer tick.Stop()

	respond := func(utts [][]int16) {
		busy = true
		var pcm []int16
		for _, u := range utts {
			pcm = append(pcm, u...)
		}
		msgs := append([]brain.Message{{Role: "system", Content: systemPrompt(acct, c.lang, strings.TrimSuffix(c.peerName, AISuffix))}},
			lastTurns(history, cfg.Talk.HistoryTurns)...)
		go func() { results <- c.think(pcm, msgs) }()
	}

	for {
		select {
		case <-c.ctx.Done():
			return
		case pcm := <-c.peer.In:
			if r := audio.RMS(pcm); r > peak {
				peak = r
			}
			for _, u := range vad.Push(pcm) {
				lastHeard, nudged = time.Now(), false
				if busy {
					pending = append(pending, u)
				} else {
					respond([][]int16{u})
				}
			}
			if vad.InSpeech() {
				lastHeard = time.Now()
				if vad.SpeechMs() >= 300 && c.peer.Speaker.Speaking() {
					c.peer.Speaker.Interrupt() // they're talking over us: stop and listen
				}
			}
		case t := <-results:
			busy = false
			if t.user != "" {
				history = append(history, brain.Message{Role: "user", Content: t.user})
				if t.reply != "" {
					history = append(history, brain.Message{Role: "assistant", Content: t.reply})
				}
			}
			if len(pending) > 0 {
				respond(pending)
				pending = nil
			}
		case <-tick.C:
			c.log.Debug("level", "peak_rms", int(peak), "in_speech", vad.InSpeech(), "speaking", c.peer.Speaker.Speaking())
			peak = 0
			if busy || c.peer.Speaker.Speaking() || vad.InSpeech() {
				continue
			}
			quiet := time.Since(lastHeard)
			switch {
			case time.Since(begin) > cfg.Talk.MaxCall:
				c.log.Info("max call length, saying goodbye")
				c.goodbye()
				return
			case quiet > cfg.Talk.IdleHangup:
				c.log.Info("nobody talking, hanging up")
				c.goodbye()
				return
			case quiet > cfg.Talk.IdleHangup/2 && !nudged:
				nudged = true
				c.say(pick(stillThere, c.lang))
			}
		}
	}
}

// think: what did they say, what do we answer, say it.
func (c *Call) think(pcm8k []int16, msgs []brain.Message) turn {
	b := c.bot.brain
	t0 := time.Now()
	text, err := b.Transcribe(c.ctx, audio.Resample(pcm8k, audio.Rate, 16000), c.lang)
	if err != nil {
		c.log.Error("stt", "err", err)
		return turn{}
	}
	if text == "" {
		return turn{}
	}
	tSTT := time.Since(t0)
	msgs = append(msgs, brain.Message{Role: "user", Content: text})
	reply, err := b.Reply(c.ctx, msgs)
	if err != nil {
		c.log.Error("llm", "err", err)
		return turn{user: text}
	}
	tLLM := time.Since(t0) - tSTT
	c.log.Info("turn", "heard_chars", len(text), "reply_chars", len(reply), "stt", tSTT.Round(time.Millisecond), "llm", tLLM.Round(time.Millisecond))
	c.log.Debug("turn text", "heard", text, "reply", reply)
	if reply != "" {
		c.say(reply)
	}
	return turn{user: text, reply: reply}
}

// say synthesizes and queues speech; it returns once it is queued.
func (c *Call) say(text string) <-chan struct{} {
	pcm, err := c.bot.brain.Speak(c.ctx, text, c.voice())
	if err != nil {
		c.log.Error("tts", "err", err)
		done := make(chan struct{})
		close(done)
		return done
	}
	return c.peer.Speaker.Play(pcm)
}

func (c *Call) voice() string {
	if v := c.bot.acct.Voices[c.lang]; v != "" {
		return v
	}
	if v := c.bot.cfg.TTS.Voices[c.lang]; v != "" {
		return v
	}
	return c.bot.cfg.TTS.Voice
}

func (c *Call) goodbye() {
	done := c.say(pick(goodbyes, c.lang))
	select {
	case <-done:
	case <-time.After(10 * time.Second):
	case <-c.ctx.Done():
	}
	sleep(c.ctx, 300*time.Millisecond)
	c.hangUp()
}

func (c *Call) hangUp() {
	c.bot.send(map[string]any{"type": "call.end", "call_id": c.id})
}

func (c *Call) close() {
	c.cancel()
	c.peer.Close()
}

func lastTurns(h []brain.Message, n int) []brain.Message {
	if len(h) > n {
		return h[len(h)-n:]
	}
	return h
}

func sleep(ctx context.Context, d time.Duration) {
	select {
	case <-ctx.Done():
	case <-time.After(d):
	}
}
