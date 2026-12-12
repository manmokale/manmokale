// Package rtc is the bot's side of the WebRTC audio call (pion). It only
// offers G.711 PCMU, which every browser supports, so no cgo codec is needed.
package rtc

import (
	"context"
	"encoding/json"
	"fmt"
	"sync"
	"time"

	"github.com/pion/interceptor"
	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"

	"github.com/pavanyewale/manmokale/bots/internal/audio"
)

// ICEServer matches the backend's match.found "ice_servers" entries.
type ICEServer struct {
	URLs       []string `json:"urls"`
	Username   string   `json:"username,omitempty"`
	Credential string   `json:"credential,omitempty"`
}

// Signal is the app's signaling payload: an SDP or an ICE candidate.
type Signal struct {
	SDP  string `json:"sdp,omitempty"`
	Type string `json:"type,omitempty"`

	Candidate     string  `json:"candidate,omitempty"`
	SDPMid        *string `json:"sdpMid,omitempty"`
	SDPMLineIndex *uint16 `json:"sdpMLineIndex,omitempty"`
}

type Peer struct {
	pc      *webrtc.PeerConnection
	Speaker *Speaker
	// In carries the other person's audio: 8 kHz PCM16 chunks.
	In chan []int16

	send        func(Signal)
	mu          sync.Mutex
	remoteSet   bool
	pending     []webrtc.ICECandidateInit
	connected   chan struct{}
	closed      chan struct{}
	onceConn    sync.Once
	onceClosed  sync.Once
	bytesIn     int64
	lastAudioAt time.Time
}

// New builds a peer connection. send delivers our SDP/candidates to the other side.
func New(ice []ICEServer, send func(Signal)) (*Peer, error) {
	m := &webrtc.MediaEngine{}
	if err := m.RegisterCodec(webrtc.RTPCodecParameters{
		RTPCodecCapability: webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypePCMU, ClockRate: 8000, Channels: 1},
		PayloadType:        0,
	}, webrtc.RTPCodecTypeAudio); err != nil {
		return nil, err
	}
	reg := &interceptor.Registry{}
	if err := webrtc.RegisterDefaultInterceptors(m, reg); err != nil {
		return nil, err
	}
	api := webrtc.NewAPI(webrtc.WithMediaEngine(m), webrtc.WithInterceptorRegistry(reg))

	conf := webrtc.Configuration{}
	for _, s := range ice {
		conf.ICEServers = append(conf.ICEServers, webrtc.ICEServer{URLs: s.URLs, Username: s.Username, Credential: s.Credential})
	}
	pc, err := api.NewPeerConnection(conf)
	if err != nil {
		return nil, err
	}
	track, err := webrtc.NewTrackLocalStaticSample(
		webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypePCMU, ClockRate: 8000, Channels: 1}, "audio", "bot")
	if err != nil {
		pc.Close()
		return nil, err
	}
	sender, err := pc.AddTrack(track)
	if err != nil {
		pc.Close()
		return nil, err
	}
	p := &Peer{
		pc: pc, Speaker: newSpeaker(track), In: make(chan []int16, 256), send: send,
		connected: make(chan struct{}), closed: make(chan struct{}),
	}
	go func() { // RTCP must be read for the interceptors to work
		buf := make([]byte, 1500)
		for {
			if _, _, err := sender.Read(buf); err != nil {
				return
			}
		}
	}()
	pc.OnTrack(func(t *webrtc.TrackRemote, _ *webrtc.RTPReceiver) {
		if t.Kind() != webrtc.RTPCodecTypeAudio {
			return
		}
		for {
			pkt, _, err := t.ReadRTP()
			if err != nil {
				return
			}
			p.mu.Lock()
			p.bytesIn += int64(len(pkt.Payload))
			p.lastAudioAt = time.Now()
			p.mu.Unlock()
			select {
			case p.In <- audio.MulawDecode(pkt.Payload):
			default: // the brain is behind; dropping is better than lagging
			}
		}
	})
	pc.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c == nil {
			return
		}
		j := c.ToJSON()
		p.send(Signal{Candidate: j.Candidate, SDPMid: j.SDPMid, SDPMLineIndex: j.SDPMLineIndex})
	})
	pc.OnConnectionStateChange(func(s webrtc.PeerConnectionState) {
		switch s {
		case webrtc.PeerConnectionStateConnected:
			p.onceConn.Do(func() { close(p.connected) })
		case webrtc.PeerConnectionStateFailed, webrtc.PeerConnectionStateClosed:
			p.onceClosed.Do(func() { close(p.closed) })
		}
	})
	return p, nil
}

// Connected is closed once media can flow.
func (p *Peer) Connected() <-chan struct{} { return p.connected }

// Closed is closed if the connection fails or closes.
func (p *Peer) Closed() <-chan struct{} { return p.closed }

// Stats: bytes of the other person's audio received, and when the last arrived.
func (p *Peer) Stats() (int64, time.Time) {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.bytesIn, p.lastAudioAt
}

// Offer starts negotiation (we are the caller).
func (p *Peer) Offer() error {
	o, err := p.pc.CreateOffer(nil)
	if err != nil {
		return err
	}
	if err := p.pc.SetLocalDescription(o); err != nil {
		return err
	}
	p.send(Signal{SDP: o.SDP, Type: "offer"})
	return nil
}

// HandleSignal applies the other side's SDP or ICE candidate.
func (p *Peer) HandleSignal(raw json.RawMessage) error {
	var s Signal
	if err := json.Unmarshal(raw, &s); err != nil {
		return err
	}
	switch {
	case s.SDP != "":
		var t webrtc.SDPType
		switch s.Type {
		case "offer":
			t = webrtc.SDPTypeOffer
		case "answer":
			t = webrtc.SDPTypeAnswer
		default:
			return fmt.Errorf("unexpected sdp type %q", s.Type)
		}
		if err := p.pc.SetRemoteDescription(webrtc.SessionDescription{Type: t, SDP: s.SDP}); err != nil {
			return err
		}
		p.mu.Lock()
		p.remoteSet = true
		pend := p.pending
		p.pending = nil
		p.mu.Unlock()
		for _, c := range pend {
			_ = p.pc.AddICECandidate(c)
		}
		if t == webrtc.SDPTypeOffer {
			a, err := p.pc.CreateAnswer(nil)
			if err != nil {
				return err
			}
			if err := p.pc.SetLocalDescription(a); err != nil {
				return err
			}
			p.send(Signal{SDP: a.SDP, Type: "answer"})
		}
	case s.Candidate != "":
		c := webrtc.ICECandidateInit{Candidate: s.Candidate, SDPMid: s.SDPMid, SDPMLineIndex: s.SDPMLineIndex}
		p.mu.Lock()
		if !p.remoteSet {
			p.pending = append(p.pending, c)
			p.mu.Unlock()
			return nil
		}
		p.mu.Unlock()
		return p.pc.AddICECandidate(c)
	}
	return nil
}

func (p *Peer) Close() {
	p.Speaker.close()
	_ = p.pc.Close()
	p.onceClosed.Do(func() { close(p.closed) })
}

// Speaker streams the bot's voice: 20 ms PCMU frames, silence when idle so
// the browser's jitter buffer stays primed.
type Speaker struct {
	track *webrtc.TrackLocalStaticSample
	mu    sync.Mutex
	queue []int16
	done  chan struct{}
	stop  chan struct{}
	once  sync.Once
}

func newSpeaker(t *webrtc.TrackLocalStaticSample) *Speaker {
	return &Speaker{track: t, stop: make(chan struct{})}
}

// Run sends frames until ctx ends or the peer closes.
func (s *Speaker) Run(ctx context.Context) {
	const n = audio.Rate / 50 // 20 ms
	tick := time.NewTicker(20 * time.Millisecond)
	defer tick.Stop()
	silence := make([]int16, n)
	for {
		select {
		case <-ctx.Done():
			return
		case <-s.stop:
			return
		case <-tick.C:
		}
		frame := silence
		s.mu.Lock()
		if len(s.queue) > 0 {
			k := min(n, len(s.queue))
			frame = make([]int16, n)
			copy(frame, s.queue[:k])
			s.queue = s.queue[k:]
			if len(s.queue) == 0 {
				s.finishLocked()
			}
		}
		s.mu.Unlock()
		_ = s.track.WriteSample(media.Sample{Data: audio.MulawEncode(frame), Duration: 20 * time.Millisecond})
	}
}

// Play queues 8 kHz PCM16; the channel closes when it has been played (or stopped).
func (s *Speaker) Play(pcm []int16) <-chan struct{} {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.queue = append(s.queue, pcm...)
	if s.done == nil {
		s.done = make(chan struct{})
	}
	return s.done
}

// Speaking reports whether audio is queued.
func (s *Speaker) Speaking() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.queue) > 0
}

// Interrupt drops whatever is still queued (the other person started talking).
func (s *Speaker) Interrupt() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.queue = nil
	s.finishLocked()
}

func (s *Speaker) finishLocked() {
	if s.done != nil {
		close(s.done)
		s.done = nil
	}
}

func (s *Speaker) close() {
	s.once.Do(func() { close(s.stop) })
	s.Interrupt()
}
