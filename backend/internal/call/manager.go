package call

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"sync"
	"time"

	"github.com/pavanyewale/manmokale/backend/internal/matching"
	"github.com/pavanyewale/manmokale/backend/internal/user"
)

// Notifier pushes a message to a connected user. Implemented by the WebSocket hub.
type Notifier interface {
	Send(userID string, msg any) bool
}

type Authorizer interface {
	Authorize(ctx context.Context, userID, gender string) (int64, error)
}

type PairRecorder interface {
	RecordPair(a, b string)
}

type Options struct {
	LongCallSeconds int
	ICEServers      any
	// How long the pair has to get audio flowing after a match.
	ConnectTimeout time.Duration
	// How long a call survives its user's signaling socket dropping (media may still flow).
	DisconnectGrace time.Duration
	// OnEnded runs when a call ends, before call.ended is sent (gift settlement).
	// What it returns per user is merged into that user's call.ended message.
	OnEnded func(ctx context.Context, callID string) map[string]map[string]any
	// ChargeMinute charges minute n of a paid call (safe to repeat). It
	// returns ErrCantPay when the payer can't pay it: the call is cut.
	ChargeMinute func(ctx context.Context, callID, payer, host string, rate int64, n int) (balance, earned int64, err error)
}

// ErrCantPay: the payer of a paid call has no money for the next minute.
var ErrCantPay = errors.New("cant_pay")

type session struct {
	id         string
	a, b       Participant // a = caller (sends the WebRTC offer)
	matchedAt  time.Time
	startedAt  time.Time
	video      bool
	direct     bool   // can be switched to video
	videoAsk   string // who asked to switch to video, waiting for the other
	earned     int64  // what the host has earned so far (shown in full)
	maxSeconds int64
	timer      *time.Timer // connect timeout, then max-duration cutoff
	grace      map[string]*time.Timer

	// Paid call: payer pays rate per started minute to the other person.
	rate    int64
	payer   string
	charged int         // minutes paid so far
	bill    *time.Timer // charges the next minute
}

func (s *session) host() string { return otherOf(s, s.payer) }

func (s *session) peer(uid string) (Participant, bool) {
	switch uid {
	case s.a.UserID:
		return s.b, true
	case s.b.UserID:
		return s.a, true
	}
	return Participant{}, false
}

type Manager struct {
	repo   *Repo
	users  *user.Repo
	notify Notifier
	auth   Authorizer
	pairs  PairRecorder
	opt    Options
	now    func() time.Time

	mu       sync.Mutex
	sessions map[string]*session
	byUser   map[string]*session
}

func NewManager(repo *Repo, users *user.Repo, notify Notifier, auth Authorizer, pairs PairRecorder, opt Options) *Manager {
	if opt.ConnectTimeout <= 0 {
		opt.ConnectTimeout = 30 * time.Second
	}
	if opt.DisconnectGrace <= 0 {
		opt.DisconnectGrace = 15 * time.Second
	}
	return &Manager{repo: repo, users: users, notify: notify, auth: auth, pairs: pairs, opt: opt, now: time.Now,
		sessions: map[string]*session{}, byUser: map[string]*session{}}
}

func (m *Manager) InCall(uid string) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	_, ok := m.byUser[uid]
	return ok
}

func (m *Manager) ActiveCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.sessions)
}

// OnMatch is called by the matching engine for every new pair.
func (m *Manager) OnMatch(mt matching.Match) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	s := &session{
		id:        newUUID(),
		a:         Participant{UserID: mt.A.UserID, Gender: string(mt.A.Gender)},
		b:         Participant{UserID: mt.B.UserID, Gender: string(mt.B.Gender)},
		matchedAt: m.now(),
		grace:     map[string]*time.Timer{},
		video:     mt.Video,
		direct:    mt.Direct,
	}
	if mt.Rate > 0 && m.opt.ChargeMinute != nil && (mt.Payer == s.a.UserID || mt.Payer == s.b.UserID) {
		s.rate, s.payer = mt.Rate, mt.Payer
	}
	// Balance caps call length; the tighter payer limit wins (0 = unlimited).
	// A paid call is charged by the minute instead.
	for _, p := range []Participant{s.a, s.b} {
		if s.rate > 0 {
			break
		}
		max, err := m.auth.Authorize(ctx, p.UserID, p.Gender)
		if err != nil {
			slog.Info("match dropped: not authorized", "user", p.UserID, "err", err)
			m.notify.Send(p.UserID, map[string]any{"type": "match.error", "code": err.Error()})
			// the other user goes back to searching on the client
			m.notify.Send(otherOf(s, p.UserID), map[string]any{"type": "match.retry"})
			return
		}
		if max > 0 && (s.maxSeconds == 0 || max < s.maxSeconds) {
			s.maxSeconds = max
		}
	}

	lang := ""
	if len(mt.CommonLanguages) > 0 {
		lang = mt.CommonLanguages[0]
	}
	if err := m.repo.Create(ctx, s.id, s.a.UserID, s.b.UserID, lang, s.matchedAt, s.rate, s.payer, s.video); err != nil {
		slog.Error("create call", "err", err)
		m.notify.Send(s.a.UserID, map[string]any{"type": "match.retry"})
		m.notify.Send(s.b.UserID, map[string]any{"type": "match.retry"})
		return
	}
	pa, errA := m.users.Public(ctx, s.a.UserID)
	pb, errB := m.users.Public(ctx, s.b.UserID)
	if errA != nil || errB != nil {
		slog.Error("load profiles", "a", errA, "b", errB)
		m.End(s.id, "", "internal_error")
		return
	}
	// Each side sees all the languages the other speaks (best effort).
	la, _ := m.users.Languages(ctx, s.a.UserID)
	lb, _ := m.users.Languages(ctx, s.b.UserID)

	m.mu.Lock()
	m.sessions[s.id] = s
	m.byUser[s.a.UserID] = s
	m.byUser[s.b.UserID] = s
	s.timer = time.AfterFunc(m.opt.ConnectTimeout, func() { m.End(s.id, "", "connect_timeout") })
	m.mu.Unlock()

	msg := func(role string, peer *user.PublicProfile, peerLangs []string) map[string]any {
		out := map[string]any{
			"type": "match.found", "call_id": s.id, "role": role, "peer": peer, "peer_languages": peerLangs,
			"common_languages": mt.CommonLanguages, "ice_servers": m.opt.ICEServers, "max_seconds": s.maxSeconds,
			"video": s.video,
		}
		if s.rate > 0 {
			me := s.a.UserID
			if role == "callee" {
				me = s.b.UserID
			}
			out["rate_per_minute"], out["i_pay"] = s.rate, me == s.payer
		}
		return out
	}
	slog.Info("matched", "call", s.id, "caller", s.a.UserID, "callee", s.b.UserID,
		"languages", mt.CommonLanguages, "caller_waited", s.matchedAt.Sub(mt.A.EnqueuedAt).Round(time.Second).String())
	okA := m.notify.Send(s.a.UserID, msg("caller", pb, lb))
	okB := m.notify.Send(s.b.UserID, msg("callee", pa, la))
	if !okA || !okB {
		m.End(s.id, "", "peer_unavailable")
	}
}

// Signal relays an SDP offer/answer or ICE candidate to the other participant.
func (m *Manager) Signal(uid, callID string, data json.RawMessage) {
	m.mu.Lock()
	s, ok := m.sessions[callID]
	m.mu.Unlock()
	if !ok {
		return
	}
	if peer, ok := s.peer(uid); ok {
		m.notify.Send(peer.UserID, map[string]any{"type": "signal", "call_id": callID, "data": data})
	}
}

// Reactions are the emojis people can send each other during a call. Only
// these are relayed, so the channel can't carry free text between strangers.
var Reactions = map[string]bool{
	"❤️": true, "😘": true, "😍": true, "😂": true,
	"🌹": true, "👏": true, "🔥": true, "😮": true,
}

// React relays an emoji reaction to the other person in the call.
func (m *Manager) React(uid, callID, emoji string) bool {
	if !Reactions[emoji] {
		return false
	}
	m.mu.Lock()
	s, ok := m.sessions[callID]
	m.mu.Unlock()
	if !ok {
		return false
	}
	peer, ok := s.peer(uid)
	if !ok {
		return false
	}
	m.notify.Send(peer.UserID, map[string]any{"type": "call.react", "call_id": callID, "emoji": emoji})
	return true
}

// Restore takes over connected calls left by the previous process (a deploy
// or crash). Their audio is peer-to-peer and kept flowing; both people get
// grace to reconnect their socket (the app does so within seconds). Whoever
// doesn't come back ends the call as "disconnected", which records the
// duration and settles gifts as usual.
func (m *Manager) Restore(ctx context.Context, grace time.Duration) (int, error) {
	calls, err := m.repo.ActiveCalls(ctx)
	if err != nil {
		return 0, err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, c := range calls {
		s := &session{id: c.ID, a: c.A, b: c.B, matchedAt: c.StartedAt, startedAt: c.StartedAt,
			grace: map[string]*time.Timer{}}
		if c.Rate > 0 && c.Payer != "" && m.opt.ChargeMinute != nil {
			// Charges every minute due so far (those already paid are skipped).
			s.rate, s.payer = c.Rate, c.Payer
			id := c.ID
			s.bill = time.AfterFunc(0, func() { m.bill(id) })
		}
		// Balance limits apply again from now (0 = unlimited).
		for _, p := range []Participant{s.a, s.b} {
			if s.rate > 0 {
				break
			}
			if max, err := m.auth.Authorize(ctx, p.UserID, p.Gender); err == nil && max > 0 &&
				(s.maxSeconds == 0 || max < s.maxSeconds) {
				s.maxSeconds = max
			}
		}
		if s.maxSeconds > 0 {
			id := c.ID
			left := time.Duration(s.maxSeconds)*time.Second - m.now().Sub(c.StartedAt)
			s.timer = time.AfterFunc(max(left, time.Second), func() { m.End(id, "", "balance_exhausted") })
		}
		m.sessions[s.id] = s
		m.byUser[s.a.UserID] = s
		m.byUser[s.b.UserID] = s
		for _, p := range []Participant{s.a, s.b} {
			id, uid := s.id, p.UserID
			s.grace[uid] = time.AfterFunc(grace, func() { m.End(id, uid, "disconnected") })
		}
	}
	return len(calls), nil
}

// LivePeer returns the other participant of uid's call once audio is up.
func (m *Manager) LivePeer(uid, callID string) (string, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	s, ok := m.sessions[callID]
	if !ok || s.startedAt.IsZero() {
		return "", false
	}
	p, ok := s.peer(uid)
	return p.UserID, ok
}

// Connected is sent by a client once WebRTC audio is up. The first report starts the clock.
func (m *Manager) Connected(uid, callID string) {
	m.mu.Lock()
	s, ok := m.sessions[callID]
	if !ok || !s.startedAt.IsZero() {
		m.mu.Unlock()
		return
	}
	if _, member := s.peer(uid); !member {
		m.mu.Unlock()
		return
	}
	s.startedAt = m.now()
	s.timer.Stop()
	if s.maxSeconds > 0 {
		s.timer = time.AfterFunc(time.Duration(s.maxSeconds)*time.Second, func() { m.End(callID, "", "balance_exhausted") })
	}
	started := s.startedAt
	m.mu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := m.repo.MarkStarted(ctx, callID, started); err != nil {
		slog.Error("mark started", "call", callID, "err", err)
	}
	ev := map[string]any{"type": "call.started", "call_id": callID, "started_at": started.UTC(), "max_seconds": s.maxSeconds}
	m.notify.Send(s.a.UserID, ev)
	m.notify.Send(s.b.UserID, ev)
	if s.rate > 0 {
		m.bill(callID)
	}
}

// bill charges every minute of a paid call that has started and isn't paid
// yet (the first one as soon as audio connects), then waits for the next.
// If the payer can't pay a minute, the call ends.
func (m *Manager) bill(callID string) {
	m.mu.Lock()
	s, ok := m.sessions[callID]
	if !ok || s.rate == 0 || s.startedAt.IsZero() {
		m.mu.Unlock()
		return
	}
	due := int(m.now().Sub(s.startedAt)/time.Minute) + 1
	from, payer, host, rate, started := s.charged+1, s.payer, s.host(), s.rate, s.startedAt
	m.mu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	next := started.Add(time.Duration(due) * time.Minute)
	for n := from; n <= due; n++ {
		bal, earned, err := m.opt.ChargeMinute(ctx, callID, payer, host, rate, n)
		if errors.Is(err, ErrCantPay) {
			slog.Info("paid call out of money", "call", callID, "minute", n)
			m.End(callID, "", "balance_exhausted")
			return
		}
		if err != nil {
			// Try again shortly; the minute is charged once it goes through.
			slog.Error("charge minute", "call", callID, "minute", n, "err", err)
			next = m.now().Add(10 * time.Second)
			break
		}
		m.mu.Lock()
		if s.charged < n {
			s.charged = n
			s.earned += earned
		}
		total := s.earned
		m.mu.Unlock()
		m.notify.Send(payer, map[string]any{"type": "call.billing", "call_id": callID, "minutes": n,
			"rate_per_minute": rate, "balance": bal, "paid_until": started.Add(time.Duration(n) * time.Minute).UTC()})
		m.notify.Send(host, map[string]any{"type": "call.billing", "call_id": callID, "minutes": n,
			"rate_per_minute": rate, "earned": total})
	}
	m.mu.Lock()
	if _, live := m.sessions[callID]; live {
		if s.bill != nil {
			s.bill.Stop()
		}
		s.bill = time.AfterFunc(max(next.Sub(m.now()), 0), func() { m.bill(callID) })
	}
	m.mu.Unlock()
}

// ErrNoVideo: the call can't be switched to video (not live, not a direct
// call, already video, or a request is pending).
var ErrNoVideo = errors.New("video_not_allowed")

// videoRate is what a paid call costs per minute once it is video: the
// host's video rate, or the current rate if they don't set one. Free calls
// stay free.
func (m *Manager) videoRate(ctx context.Context, rate int64, host string) int64 {
	if rate == 0 {
		return 0
	}
	if p, err := m.users.Public(ctx, host); err == nil && p.VideoRatePerMinute > 0 {
		return p.VideoRatePerMinute
	}
	return rate
}

// VideoRequest: uid asks to turn a live direct voice call into video. The
// other person is asked (with the new rate if they pay it).
func (m *Manager) VideoRequest(uid, callID string) error {
	m.mu.Lock()
	s, ok := m.sessions[callID]
	if !ok || s.startedAt.IsZero() || !s.direct || s.video || s.videoAsk != "" {
		m.mu.Unlock()
		return ErrNoVideo
	}
	other, member := s.peer(uid)
	if !member {
		m.mu.Unlock()
		return ErrNoVideo
	}
	s.videoAsk = uid
	rate, payer, host := s.rate, s.payer, ""
	if rate > 0 {
		host = s.host()
	}
	m.mu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	m.notify.Send(other.UserID, map[string]any{"type": "call.video_request", "call_id": callID,
		"rate_per_minute": m.videoRate(ctx, rate, host), "i_pay": other.UserID == payer})
	return nil
}

// VideoAnswer: the person asked accepts or declines. On accept the call is
// video from now on (and paid at the video rate from the next minute).
func (m *Manager) VideoAnswer(uid, callID string, accept bool) {
	m.mu.Lock()
	s, ok := m.sessions[callID]
	if !ok || s.videoAsk == "" || s.videoAsk == uid {
		m.mu.Unlock()
		return
	}
	if _, member := s.peer(uid); !member {
		m.mu.Unlock()
		return
	}
	asker := s.videoAsk
	s.videoAsk = ""
	rate, host := s.rate, ""
	if rate > 0 {
		host = s.host()
	}
	m.mu.Unlock()

	if !accept {
		m.notify.Send(asker, map[string]any{"type": "call.video_declined", "call_id": callID})
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	newRate := m.videoRate(ctx, rate, host)
	m.mu.Lock()
	if _, live := m.sessions[callID]; !live {
		m.mu.Unlock()
		return
	}
	s.video = true
	s.rate = newRate
	a, b := s.a.UserID, s.b.UserID
	m.mu.Unlock()
	if err := m.repo.SetVideo(ctx, callID, newRate); err != nil {
		slog.Error("set video", "call", callID, "err", err)
	}
	slog.Info("call switched to video", "call", callID, "rate", newRate)
	ev := map[string]any{"type": "call.video_on", "call_id": callID, "rate_per_minute": newRate}
	m.notify.Send(a, ev)
	m.notify.Send(b, ev)
}

// End finishes a call. by is the user who hung up, or "" for a server decision.
func (m *Manager) End(callID, by, reason string) {
	m.mu.Lock()
	s, ok := m.sessions[callID]
	if ok {
		delete(m.sessions, callID)
		delete(m.byUser, s.a.UserID)
		delete(m.byUser, s.b.UserID)
		if s.timer != nil {
			s.timer.Stop()
		}
		if s.bill != nil {
			s.bill.Stop()
		}
		for _, t := range s.grace {
			t.Stop()
		}
	}
	m.mu.Unlock()
	if !ok {
		// Not (or no longer) in memory: it may still be a just-created DB row.
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = m.repo.End(ctx, EndParams{CallID: callID, EndedAt: m.now(), Reason: reason})
		return
	}
	endedAt := m.now()
	var dur int64
	if !s.startedAt.IsZero() {
		dur = int64(endedAt.Sub(s.startedAt).Seconds())
		if s.maxSeconds > 0 && dur > s.maxSeconds {
			dur = s.maxSeconds
		}
	}
	var endedBy *string
	if by != "" {
		endedBy = &by
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := m.repo.End(ctx, EndParams{
		CallID: callID, A: s.a, B: s.b, EndedAt: endedAt, DurationSeconds: dur,
		Reason: reason, EndedBy: endedBy, LongCallSeconds: m.opt.LongCallSeconds, Paid: s.rate > 0,
	}); err != nil {
		slog.Error("end call", "call", callID, "err", err)
	}
	m.pairs.RecordPair(s.a.UserID, s.b.UserID)

	var extra map[string]map[string]any
	if m.opt.OnEnded != nil {
		extra = m.opt.OnEnded(ctx, callID)
	}
	for _, p := range []Participant{s.a, s.b} {
		msg := map[string]any{
			"type": "call.ended", "call_id": callID, "reason": reason,
			"duration_seconds": dur, "ended_by_me": by == p.UserID,
		}
		for k, v := range extra[p.UserID] {
			msg[k] = v
		}
		m.notify.Send(p.UserID, msg)
	}
	slog.Info("call ended", "call", callID, "duration", dur, "reason", reason)
}

// EndFor hangs up whatever call uid is on (if callID matches or is empty).
func (m *Manager) EndFor(uid, callID, reason string) {
	m.mu.Lock()
	s, ok := m.byUser[uid]
	m.mu.Unlock()
	if ok && (callID == "" || callID == s.id) {
		m.End(s.id, uid, reason)
	}
}

// UserDisconnected starts a grace timer: if the user doesn't reconnect, the call ends.
func (m *Manager) UserDisconnected(uid string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	s, ok := m.byUser[uid]
	if !ok {
		return
	}
	if t := s.grace[uid]; t != nil {
		t.Stop()
	}
	id := s.id
	s.grace[uid] = time.AfterFunc(m.opt.DisconnectGrace, func() { m.End(id, uid, "disconnected") })
}

// UserConnected cancels a pending disconnect and tells the client about its live call.
func (m *Manager) UserConnected(uid string) {
	m.mu.Lock()
	s, ok := m.byUser[uid]
	if ok {
		if t := s.grace[uid]; t != nil {
			t.Stop()
			delete(s.grace, uid)
		}
	}
	m.mu.Unlock()
	if ok {
		m.notify.Send(uid, map[string]any{"type": "call.resumed", "call_id": s.id})
	}
}

func otherOf(s *session, uid string) string {
	if s.a.UserID == uid {
		return s.b.UserID
	}
	return s.a.UserID
}

func newUUID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:])
}
