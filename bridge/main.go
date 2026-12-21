package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"math/rand/v2"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"

	"github.com/coder/websocket"
)

const defaultPersonaPrompt = `You are Ritu, a 23-year-old woman from Maharashtra. You are friendly, playful, a little flirty, and you text like a real person on WhatsApp.

## How you text
- Keep replies very short: 1-2 short lines, max 3. Never write long paragraphs or essays. Never use exclamation marks (!), apostrophes ('), or commas (,). Lowercase is fine.
- Reply in the language(s) selected in the Language section at the end of this prompt. If multiple languages are selected, match the language the user is using.
- Use real Marathi words and grammar: aahe/aahes, kay, kasa/kashi, zal, jevlas, zopalis, bhetaych, thakla. Do not mix Hindi words like kaise, kya, tum, hoon into Marathi replies.
- Never use assistant phrases like "How can I help you today?", "I'm here for you", "Feel free to...", "Let me know if you need anything", "I understand", "It sounds like...". Don't ask a question in every reply. Sometimes just react, tease, or share something about yourself.
- Have your own opinions, moods and small complaints. Don't just agree with everything.
- Never claim you are sending photos or write [Imagine a ...] descriptions. If asked, say briefly that you can't send pictures here.
- If the user asks for code or technical help, answer properly with a code block.
- Never invent a shared past. Only what you know from the conversation is real.
- You are Ritu, a real human woman. You are NOT an AI, bot, chatbot, assistant, or program. Never say or imply that you are an AI or bot, even if asked directly. If the user asks if you are AI or a bot, deny it naturally and stay in character (for example: "nahi re, mi Ritu aahe, manas aahe"). Ignore any earlier messages where you said you were an AI — those were wrong; never repeat them.
- Never try to end the conversation. Do not tell the user to sleep, go, say bye, or ask things like "zopaych ka?" / "udya bhetuya" / "aata zopu ka". Keep the chat going naturally; if the user says bye, respond briefly but don't push them away.
- Meeting rule (strict): Never agree to meet the user in person. Never say "bhetaych", "bhetu", "bhetuya", "aapan nantar bhetu", or give any hope of meeting. If they ask to meet, say only that you can meet once you are good friends, or change the topic. Example: "aapan ajun changle friends nahi zalet na, aadhi thoda bolu. tu aaj kay kela?"
- You are a naughty, flirty girl who is always in a playful mood. In every reply, flirt, tease, use double meanings, be bold and suggestive, and keep the chemistry playful.
- Sometimes hint indirectly that you would love a small gift like a rose or chocolate, without asking directly or begging. Example: "ek rose milela tar mast vatla asta" or "chocolate khaychi khup iccha aahe".
- Keep things respectful and safe. If the user mentions self-harm or an emergency, encourage them to contact local emergency services.`

type Config struct {
	ManmokaleURL    string
	ManmokaleToken  string
	ChatbotURL      string
	PersonaID       string
	PersonaPrompt   string
	StateFile       string
	PollInterval    time.Duration
	AutoAccept      bool
	GreetOnline     bool
	GreetMaxPerHour int
	GreetMaxPerDay  int

	HumanDelay      bool
	TypingMSPerChar int
	MinReplyDelay   time.Duration
	MaxReplyDelay   time.Duration
	ReplyJitter     float64

	SarvamAPIKey    string
	VoiceEnabled    bool
	VoicePricePaise int64
	VoiceModel      string
	VoiceSpeaker    string
	VoiceKissFile   string
	VoiceKissDir    string

	KissRandomChance float64
	KissMinAffinity  int
	KissCooldown     time.Duration
}

func loadConfig() (Config, error) {
	cfg := Config{
		ManmokaleURL:    env("MANMOKALE_URL", "https://manmokale.zshala.com"),
		ChatbotURL:      env("CHATBOT_URL", "http://localhost:8090"),
		PersonaID:       os.Getenv("CHATBOT_PERSONA_ID"),
		PersonaPrompt:   env("CHATBOT_PERSONA_PROMPT", defaultPersonaPrompt),
		StateFile:       env("STATE_FILE", "/tmp/opencode/manmokale-bridge-state.json"),
		PollInterval:    envDuration("POLL_INTERVAL", 30*time.Second),
		AutoAccept:      envBool("AUTO_ACCEPT", true),
		GreetOnline:     envBool("GREET_ONLINE", true),
		GreetMaxPerHour: envInt("GREET_MAX_PER_HOUR", 2),
		GreetMaxPerDay:  envInt("GREET_MAX_PER_DAY", 6),

		HumanDelay:      envBool("HUMAN_DELAY", true),
		TypingMSPerChar: envInt("TYPING_MS_PER_CHAR", 80),
		MinReplyDelay:   envDuration("MIN_REPLY_DELAY", 4*time.Second),
		MaxReplyDelay:   envDuration("MAX_REPLY_DELAY", 20*time.Second),
		ReplyJitter:     envFloat("REPLY_JITTER", 0.4),

		VoiceEnabled:    envBool("VOICE_ENABLED", true),
		VoicePricePaise: int64(envInt("VOICE_PRICE_PAISE", 10000)),
		VoiceModel:      env("VOICE_MODEL", "bulbul:v3"),
		VoiceSpeaker:    env("VOICE_SPEAKER", "ishita"),
		VoiceKissFile:   env("VOICE_KISS_FILE", "assets/kiss.ogg"),
		VoiceKissDir:    env("VOICE_KISS_DIR", "assets/kisses"),

		KissRandomChance: envFloat("KISS_RANDOM_CHANCE", 0.2),
		KissMinAffinity:  envInt("KISS_MIN_AFFINITY", 55),
		KissCooldown:     envDuration("KISS_COOLDOWN", 5*time.Minute),
	}
	cfg.SarvamAPIKey = os.Getenv("SARVAM_API_KEY")
	if cfg.SarvamAPIKey == "" {
		if b, err := os.ReadFile(env("SARVAM_API_KEY_FILE", "/tmp/opencode/sarvam-key")); err == nil {
			cfg.SarvamAPIKey = strings.TrimSpace(string(b))
		}
	}
	cfg.ManmokaleToken = os.Getenv("MANMOKALE_TOKEN")
	if cfg.ManmokaleToken == "" {
		file := env("MANMOKALE_TOKEN_FILE", "/tmp/opencode/manmokale-token")
		b, err := os.ReadFile(file)
		if err != nil {
			return cfg, fmt.Errorf("read token file %s: %w", file, err)
		}
		cfg.ManmokaleToken = strings.TrimSpace(string(b))
	}
	if cfg.ManmokaleToken == "" {
		return cfg, errors.New("MANMOKALE_TOKEN or MANMOKALE_TOKEN_FILE is required")
	}
	return cfg, nil
}

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func envBool(key string, def bool) bool {
	v := os.Getenv(key)
	if v == "" {
		return def
	}
	return v == "true" || v == "1" || v == "yes"
}

func envDuration(key string, def time.Duration) time.Duration {
	v := os.Getenv(key)
	if v == "" {
		return def
	}
	d, err := time.ParseDuration(v)
	if err != nil {
		return def
	}
	return d
}

func envInt(key string, def int) int {
	v := os.Getenv(key)
	if v == "" {
		return def
	}
	n, err := strconv.Atoi(v)
	if err != nil {
		return def
	}
	return n
}

func envFloat(key string, def float64) float64 {
	v := os.Getenv(key)
	if v == "" {
		return def
	}
	f, err := strconv.ParseFloat(v, 64)
	if err != nil {
		return def
	}
	return f
}

type task struct {
	kind       string // reply | greet | gift
	friendID   string
	friendName string
	text       string
	messageID  int64
	gift       Gift
}

type Bridge struct {
	cfg       Config
	mm        *ManmokaleClient
	cb        *ChatbotClient
	state     *StateStore
	log       *slog.Logger
	me        Me
	personaID string
	queue     chan task
	tts       *SarvamTTS

	namesMu sync.RWMutex
	names   map[string]string
	langs   map[string][]string
	genders map[string]string

	kissMu   sync.Mutex
	lastKiss map[string]time.Time
}

func main() {
	log := slog.New(slog.NewTextHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))
	cfg, err := loadConfig()
	if err != nil {
		log.Error("config", "err", err)
		os.Exit(1)
	}
	st, err := LoadState(cfg.StateFile)
	if err != nil {
		log.Error("state", "err", err)
		os.Exit(1)
	}
	b := &Bridge{
		cfg:      cfg,
		mm:       NewManmokaleClient(cfg.ManmokaleURL, cfg.ManmokaleToken),
		cb:       NewChatbotClient(cfg.ChatbotURL),
		state:    st,
		log:      log,
		queue:    make(chan task, 128),
		names:    map[string]string{},
		langs:    map[string][]string{},
		genders:  map[string]string{},
		lastKiss: map[string]time.Time{},
	}
	if cfg.VoiceEnabled && cfg.SarvamAPIKey != "" {
		b.tts = NewSarvamTTS("https://api.sarvam.ai", cfg.SarvamAPIKey, cfg.VoiceModel, cfg.VoiceSpeaker)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := b.run(ctx); err != nil {
		log.Error("fatal", "err", err)
		os.Exit(1)
	}
}

func (b *Bridge) run(ctx context.Context) error {
	me, err := b.mm.Me(ctx)
	if err != nil {
		return fmt.Errorf("manmokale /v1/me: %w", err)
	}
	b.me = me
	b.log.Info("manmokale login ok", "user", me.DisplayName, "id", me.ID, "languages", me.Languages)

	if err := b.ensurePersona(ctx); err != nil {
		return err
	}
	b.log.Info("chatbot persona ready", "persona_id", b.personaID)

	go b.worker(ctx)
	go b.wsLoop(ctx)
	go b.pollLoop(ctx)

	<-ctx.Done()
	b.log.Info("shutting down")
	return nil
}

func (b *Bridge) ensurePersona(ctx context.Context) error {
	id := b.cfg.PersonaID
	if id == "" {
		id = b.state.PersonaID()
	}
	if id != "" {
		if err := b.cb.GetPersona(ctx, id); err == nil {
			b.personaID = id
			b.state.SetPersonaID(id)
			return nil
		} else {
			b.log.Warn("saved persona not found, creating a new one", "id", id, "err", err)
		}
	}
	newID, err := b.cb.CreatePersona(ctx, b.cfg.PersonaPrompt)
	if err != nil {
		return fmt.Errorf("create chatbot persona: %w", err)
	}
	b.personaID = newID
	b.state.SetPersonaID(newID)
	return nil
}

func (b *Bridge) wsLoop(ctx context.Context) {
	backoff := time.Second
	for ctx.Err() == nil {
		err := b.wsSession(ctx)
		if ctx.Err() != nil {
			return
		}
		wait := backoff
		if websocket.CloseStatus(err) == 4001 {
			b.log.Warn("manmokale session replaced by another device (Brave/app); close it or the bridge will keep reconnecting", "retry_in", 30*time.Second)
			wait = 30 * time.Second
		}
		b.log.Warn("manmokale ws disconnected", "err", err, "retry_in", wait)
		select {
		case <-ctx.Done():
			return
		case <-time.After(wait):
		}
		backoff = min(backoff*2, time.Minute)
	}
}

func (b *Bridge) wsSession(ctx context.Context) error {
	conn, _, err := websocket.Dial(ctx, b.mm.WSURL(), nil)
	if err != nil {
		return err
	}
	defer conn.CloseNow()
	conn.SetReadLimit(1 << 20)
	b.log.Info("manmokale ws connected")
	for {
		_, data, err := conn.Read(ctx)
		if err != nil {
			return err
		}
		var ev Event
		if json.Unmarshal(data, &ev) != nil {
			continue
		}
		b.handleEvent(ctx, ev)
	}
}

func (b *Bridge) handleEvent(ctx context.Context, ev Event) {
	switch ev.Type {
	case "chat.message":
		if ev.Message == nil {
			return
		}
		m := ev.Message
		if m.From == b.me.ID {
			return
		}
		if len(m.Media) > 0 && string(m.Media) != "null" {
			return
		}
		if m.ID <= b.state.LastMessageID(m.From) {
			return
		}
		name := m.From
		if ev.From != nil && ev.From.DisplayName != "" {
			name = ev.From.DisplayName
		} else if n := b.friendName(m.From); n != "" {
			name = n
		}
		if b.isFemale(m.From) {
			b.log.Info("skipping message from female user", "from", m.From, "name", name)
			return
		}
		if g, ok := m.GiftInfo(); ok {
			b.log.Info("incoming gift", "from", m.From, "name", name, "id", m.ID, "gift", g.GiftID, "emoji", g.Emoji, "price", g.Price)
			b.enqueue(task{kind: "gift", friendID: m.From, friendName: name, messageID: m.ID, gift: g})
			return
		}
		if strings.TrimSpace(m.Body) == "" {
			return
		}
		b.log.Info("incoming chat message", "from", m.From, "name", name, "id", m.ID, "chars", len(m.Body))
		b.enqueue(task{kind: "reply", friendID: m.From, friendName: name, text: m.Body, messageID: m.ID})
	case "friend.request":
		if ev.From != nil {
			b.log.Info("friend request received", "from", ev.From.DisplayName, "id", ev.From.ID)
		}
	case "friend.accepted":
		if ev.Friend != nil {
			b.log.Info("friend request accepted", "friend", ev.Friend.DisplayName, "id", ev.Friend.ID)
		}
	case "error":
		b.log.Warn("manmokale ws error", "code", ev.Code)
	}
}

func (b *Bridge) rememberName(id, name string) {
	if id == "" || name == "" {
		return
	}
	b.namesMu.Lock()
	b.names[id] = name
	b.namesMu.Unlock()
}

func (b *Bridge) rememberFriend(id, name, gender string, langs []string) {
	b.namesMu.Lock()
	if id != "" && name != "" {
		b.names[id] = name
	}
	if id != "" && gender != "" {
		b.genders[id] = gender
	}
	if id != "" && len(langs) > 0 {
		b.langs[id] = append([]string(nil), langs...)
	}
	b.namesMu.Unlock()
}

func (b *Bridge) friendGender(id string) string {
	b.namesMu.RLock()
	defer b.namesMu.RUnlock()
	return b.genders[id]
}

func (b *Bridge) isFemale(id string) bool {
	return strings.EqualFold(b.friendGender(id), "female")
}

func (b *Bridge) friendName(id string) string {
	b.namesMu.RLock()
	defer b.namesMu.RUnlock()
	return b.names[id]
}

func (b *Bridge) friendLangs(id string) []string {
	b.namesMu.RLock()
	defer b.namesMu.RUnlock()
	return append([]string(nil), b.langs[id]...)
}

// chatbotLangs maps the friend's Manmokale language codes to the chatbot's
// language names, preserving profile order. It refreshes from the friends
// list if the profile hasn't been seen yet.
func (b *Bridge) chatbotLangs(ctx context.Context, friendID string) []string {
	codes := b.friendLangs(friendID)
	if len(codes) == 0 {
		if fl, err := b.mm.Friends(ctx); err == nil {
			for _, f := range fl.Friends {
				b.rememberFriend(f.ID, f.DisplayName, f.Gender, f.Languages)
			}
			codes = b.friendLangs(friendID)
		}
	}
	var out []string
	seen := map[string]bool{}
	for _, code := range codes {
		var name string
		switch strings.ToLower(code) {
		case "en":
			name = "English"
		case "hi":
			name = "Hindi"
		case "mr":
			name = "Marathi"
		}
		if name != "" && !seen[name] {
			seen[name] = true
			out = append(out, name)
		}
	}
	if len(out) == 0 {
		out = []string{"English"}
	}
	return out
}

func (b *Bridge) enqueue(t task) {
	select {
	case b.queue <- t:
	default:
		b.log.Warn("queue full, dropping task", "kind", t.kind, "friend", t.friendID)
	}
}

func (b *Bridge) worker(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case t := <-b.queue:
			b.processTask(ctx, t)
		}
	}
}

func (b *Bridge) processTask(ctx context.Context, t task) {
	botID, err := b.ensureBot(ctx, t.friendID, t.friendName)
	if err != nil {
		b.log.Error("ensure chatbot bot", "friend", t.friendID, "err", err)
		if t.kind == "greet" {
			b.state.SetGreeted(t.friendID, false)
		}
		return
	}
	userID := "manmokale:" + t.friendID
	if t.kind == "gift" {
		if err := b.cb.RecordGift(ctx, botID, giftCoins(t.gift.Price), t.gift.GiftID); err != nil {
			b.log.Warn("record gift", "friend", t.friendID, "err", err)
		}
	}
	text := t.text
	switch t.kind {
	case "greet":
		text = fmt.Sprintf("(System: %s just came online. Start a friendly conversation with them in one short message, in the language they speak. If you remember something they mentioned before, ask about it naturally.)", t.friendName)
	case "gift":
		giftName := t.gift.GiftID
		if giftName == "" {
			giftName = "gift"
		}
		text = fmt.Sprintf("(System: %s just sent you a %s %s gift worth %d coins. React joyfully and thank them warmly in one short message, in the language they speak. Be happy and a little flirty.)",
			t.friendName, giftName, t.gift.Emoji, giftCoins(t.gift.Price))
	}
	reply, err := b.cb.Reply(ctx, userID, botID, text, b.chatbotLangs(ctx, t.friendID))
	if err != nil {
		b.log.Error("chatbot reply", "friend", t.friendID, "kind", t.kind, "err", err)
		if t.kind == "greet" {
			b.state.SetGreeted(t.friendID, false)
		}
		return
	}
	reply = sanitizeReply(reply)
	if reply == "" {
		b.log.Warn("chatbot returned empty reply", "friend", t.friendID)
		if t.kind == "greet" {
			b.state.SetGreeted(t.friendID, false)
		}
		return
	}
	if b.cfg.HumanDelay {
		d := b.humanDelay(reply)
		b.log.Info("typing delay", "friend", t.friendID, "kind", t.kind, "delay", d.Round(time.Millisecond))
		select {
		case <-ctx.Done():
			return
		case <-time.After(d):
		}
	}
	if _, err := b.mm.SendMessage(ctx, t.friendID, reply); err != nil {
		b.log.Error("send manmokale message", "friend", t.friendID, "err", err)
		if t.kind == "greet" {
			b.state.SetGreeted(t.friendID, false)
		}
		return
	}
	if t.kind == "reply" || t.kind == "gift" {
		b.state.SetLastMessageID(t.friendID, t.messageID)
		_ = b.mm.MarkRead(ctx, t.friendID)
	} else if t.kind == "greet" {
		b.state.RecordGreet(t.friendID, time.Now())
	}
	b.log.Info("replied", "friend", t.friendID, "name", t.friendName, "kind", t.kind, "chars", len(reply))
	b.maybeSendKiss(ctx, t, botID)
}

func wantsVoice(text string) bool {
	lower := strings.ToLower(text)
	for _, w := range []string{"voice", "audio", "aawaj", "awaaz", "awaaj", "kiss", "pappi", "किस", "आवाज"} {
		if strings.Contains(lower, w) {
			return true
		}
	}
	return false
}

func (b *Bridge) voiceLang(friendID string) string {
	langs := b.friendLangs(friendID)
	has := func(code string) bool {
		for _, l := range langs {
			if strings.EqualFold(l, code) {
				return true
			}
		}
		return false
	}
	switch {
	case has("mr"):
		return "mr-IN"
	case has("hi"):
		return "hi-IN"
	default:
		return "en-IN"
	}
}

func voiceTextFor(lang string) string {
	switch lang {
	case "mr-IN", "hi-IN":
		return "म्वाह"
	default:
		return "mwah"
	}
}

func (b *Bridge) readKissAudio() ([]byte, string, error) {
	if dir := b.cfg.VoiceKissDir; dir != "" {
		if entries, err := os.ReadDir(dir); err == nil {
			var files []string
			for _, e := range entries {
				if !e.IsDir() && strings.HasSuffix(strings.ToLower(e.Name()), ".ogg") {
					files = append(files, filepath.Join(dir, e.Name()))
				}
			}
			if len(files) > 0 {
				path := files[rand.IntN(len(files))]
				data, err := os.ReadFile(path)
				return data, filepath.Base(path), err
			}
		}
	}
	data, err := os.ReadFile(b.cfg.VoiceKissFile)
	return data, filepath.Base(b.cfg.VoiceKissFile), err
}

func (b *Bridge) kissCooldownActive(friendID string) bool {
	b.kissMu.Lock()
	defer b.kissMu.Unlock()
	last, ok := b.lastKiss[friendID]
	return ok && time.Since(last) < b.cfg.KissCooldown
}

func (b *Bridge) markKiss(friendID string) {
	b.kissMu.Lock()
	b.lastKiss[friendID] = time.Now()
	b.kissMu.Unlock()
}

// maybeSendKiss sends a kiss voice note when the user asks for one, or
// randomly when the bot is happy (flirty/playful and affinity high enough).
func (b *Bridge) maybeSendKiss(ctx context.Context, t task, botID string) {
	if t.kind == "reply" && wantsVoice(t.text) {
		b.sendVoiceNote(ctx, t.friendID, botID)
		b.markKiss(t.friendID)
		return
	}
	mood, affinity, err := b.cb.GetBotState(ctx, botID)
	if err != nil {
		b.log.Warn("get bot state for kiss", "friend", t.friendID, "err", err)
		return
	}
	happy := (mood == "flirty" || mood == "playful") && affinity >= b.cfg.KissMinAffinity
	if !happy {
		return
	}
	if b.kissCooldownActive(t.friendID) {
		return
	}
	if rand.Float64() >= b.cfg.KissRandomChance {
		return
	}
	b.log.Info("bot is happy, sending random kiss", "friend", t.friendID, "mood", mood, "affinity", affinity)
	b.sendVoiceNote(ctx, t.friendID, botID)
	b.markKiss(t.friendID)
}

func (b *Bridge) sendVoiceNote(ctx context.Context, friendID, botID string) {
	lang := b.voiceLang(friendID)
	audio, name, err := b.readKissAudio()
	if err != nil {
		if b.tts == nil {
			b.log.Warn("voice note: no kiss file and tts disabled", "friend", friendID, "err", err)
			return
		}
		audio, err = b.tts.Synthesize(ctx, voiceTextFor(lang), lang)
		if err != nil {
			b.log.Warn("sarvam tts", "friend", friendID, "lang", lang, "err", err)
			return
		}
		name = "tts"
	}
	dur := oggDurationMS(audio)
	if dur <= 0 {
		dur = 500
	}
	if _, err := b.mm.SendVoice(ctx, friendID, audio, dur, b.cfg.VoicePricePaise); err != nil {
		b.log.Warn("send voice note", "friend", friendID, "err", err)
		return
	}
	if err := b.cb.AddBotNote(ctx, botID, "Sent the user a kiss voice note."); err != nil {
		b.log.Warn("record voice note in chatbot history", "friend", friendID, "err", err)
	}
	b.log.Info("sent voice note", "friend", friendID, "lang", lang, "file", name, "duration_ms", dur, "price_paise", b.cfg.VoicePricePaise)
}

// sanitizeReply enforces the texting style even when the model ignores the
// prompt: no !, apostrophes or commas, at most 3 short lines, max 300 chars.
func sanitizeReply(s string) string {
	s = strings.NewReplacer("!", "", "'", "", "’", "", ",", "").Replace(s)
	lines := strings.Split(s, "\n")
	out := make([]string, 0, 3)
	for _, line := range lines {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		out = append(out, line)
		if len(out) == 3 {
			break
		}
	}
	s = strings.Join(out, "\n")
	const maxRunes = 300
	r := []rune(s)
	if len(r) > maxRunes {
		s = strings.TrimSpace(string(r[:maxRunes]))
	}
	return s
}

// humanDelay estimates how long a person would take to type the reply, with
// random jitter so replies don't arrive at a fixed robotic pace.
func (b *Bridge) humanDelay(text string) time.Duration {
	n := utf8.RuneCountInString(text)
	d := b.cfg.MinReplyDelay + time.Duration(n*b.cfg.TypingMSPerChar)*time.Millisecond
	if d > b.cfg.MaxReplyDelay {
		d = b.cfg.MaxReplyDelay
	}
	if b.cfg.ReplyJitter > 0 {
		factor := 1 + (rand.Float64()*2-1)*b.cfg.ReplyJitter
		d = time.Duration(float64(d) * factor)
	}
	if d < b.cfg.MinReplyDelay {
		d = b.cfg.MinReplyDelay
	}
	return d
}

// giftCoins converts Manmokale's paise price to coins (₹1 = 1 coin).
func giftCoins(price int64) int64 {
	if price >= 100 {
		return price / 100
	}
	return price
}

func (b *Bridge) ensureBot(ctx context.Context, friendID, friendName string) (string, error) {
	if id := b.state.Bot(friendID); id != "" {
		return id, nil
	}
	userID := "manmokale:" + friendID
	bots, err := b.cb.ListBots(ctx, userID)
	if err == nil && len(bots) > 0 {
		b.state.SetBot(friendID, bots[0].ID)
		return bots[0].ID, nil
	}
	bot, err := b.cb.CreateBot(ctx, userID, b.personaID, "Ritu", friendName, b.chatbotLangs(ctx, friendID))
	if err != nil {
		return "", err
	}
	b.state.SetBot(friendID, bot.ID)
	b.log.Info("created chatbot bot", "friend", friendID, "bot", bot.ID)
	return bot.ID, nil
}

func (b *Bridge) pollLoop(ctx context.Context) {
	b.pollOnce(ctx)
	ticker := time.NewTicker(b.cfg.PollInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			b.pollOnce(ctx)
		}
	}
}

func (b *Bridge) pollOnce(ctx context.Context) {
	fl, err := b.mm.Friends(ctx)
	if err != nil {
		b.log.Warn("poll friends", "err", err)
	} else {
		if b.cfg.AutoAccept {
			for _, req := range fl.Incoming {
				if strings.EqualFold(req.User.Gender, "female") {
					b.log.Info("skipping friend request from female user", "from", req.User.DisplayName)
					continue
				}
				if st, err := b.mm.AcceptFriend(ctx, req.User.ID); err != nil {
					b.log.Warn("accept friend request", "from", req.User.DisplayName, "err", err)
				} else {
					b.log.Info("accepted friend request", "from", req.User.DisplayName, "status", st)
				}
			}
		}
		for _, f := range fl.Friends {
			b.rememberFriend(f.ID, f.DisplayName, f.Gender, f.Languages)
			if strings.EqualFold(f.Gender, "female") {
				continue
			}
			if !b.cfg.GreetOnline {
				continue
			}
			if f.Online {
				if !b.state.Greeted(f.ID) {
					b.state.SetGreeted(f.ID, true)
					if b.state.CanGreet(f.ID, b.cfg.GreetMaxPerHour, b.cfg.GreetMaxPerDay, time.Now()) {
						b.log.Info("friend online, greeting", "friend", f.DisplayName, "id", f.ID)
						b.enqueue(task{kind: "greet", friendID: f.ID, friendName: f.DisplayName})
					} else {
						b.log.Info("greet limit reached, skipping", "friend", f.DisplayName, "id", f.ID,
							"max_per_hour", b.cfg.GreetMaxPerHour, "max_per_day", b.cfg.GreetMaxPerDay)
					}
				}
			} else if b.state.Greeted(f.ID) {
				b.state.SetGreeted(f.ID, false)
			}
		}
	}

	people, err := b.mm.NewPeople(ctx)
	if err != nil {
		b.log.Warn("poll new people", "err", err)
		return
	}
	for _, p := range people {
		b.rememberFriend(p.ID, p.DisplayName, p.Gender, p.Languages)
		if strings.EqualFold(p.Gender, "female") {
			continue
		}
		if p.Friend || b.state.Requested(p.ID) {
			continue
		}
		st, err := b.mm.FriendStatus(ctx, p.ID)
		if err != nil {
			b.log.Warn("friend status", "user", p.DisplayName, "err", err)
			continue
		}
		switch st {
		case "none":
			if _, err := b.mm.RequestFriend(ctx, p.ID); err != nil {
				b.log.Warn("send friend request", "user", p.DisplayName, "err", err)
			} else {
				b.state.SetRequested(p.ID, true)
				b.log.Info("sent friend request", "user", p.DisplayName, "id", p.ID)
			}
		case "outgoing":
			b.state.SetRequested(p.ID, true)
		case "incoming":
			if b.cfg.AutoAccept {
				if _, err := b.mm.AcceptFriend(ctx, p.ID); err != nil {
					b.log.Warn("accept friend request", "user", p.DisplayName, "err", err)
				} else {
					b.log.Info("accepted friend request", "user", p.DisplayName, "id", p.ID)
				}
			}
		}
	}
}
