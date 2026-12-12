// Package brain is the local voice pipeline: speech-to-text (whisper.cpp
// server), the reply (any OpenAI-compatible LLM) and text-to-speech.
package brain

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/pavanyewale/manmokale/bots/internal/audio"
	"github.com/pavanyewale/manmokale/bots/internal/config"
)

type Brain struct {
	cfg  *config.Config
	http *http.Client
}

func New(cfg *config.Config) *Brain {
	return &Brain{cfg: cfg, http: &http.Client{Timeout: cfg.LLM.Timeout}}
}

// ---- speech to text ------------------------------------------------------

// Transcribe sends 16 kHz PCM16 to whisper.cpp and returns the text ("" for noise).
func (b *Brain) Transcribe(ctx context.Context, pcm16k []int16, lang string) (string, error) {
	var body bytes.Buffer
	w := multipart.NewWriter(&body)
	fw, _ := w.CreateFormFile("file", "speech.wav")
	_, _ = fw.Write(audio.WAV(pcm16k, 16000))
	_ = w.WriteField("response_format", "json")
	_ = w.WriteField("temperature", "0")
	if lang != "" {
		_ = w.WriteField("language", lang)
	}
	_ = w.Close()
	req, err := http.NewRequestWithContext(ctx, "POST", b.cfg.STT.URL, &body)
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", w.FormDataContentType())
	res, err := b.http.Do(req)
	if err != nil {
		return "", fmt.Errorf("stt: %w", err)
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(res.Body)
	if res.StatusCode != 200 {
		return "", fmt.Errorf("stt: http %d: %s", res.StatusCode, trim(raw))
	}
	var r struct {
		Text string `json:"text"`
	}
	if err := json.Unmarshal(raw, &r); err != nil {
		return "", fmt.Errorf("stt: %w", err)
	}
	return cleanTranscript(r.Text), nil
}

var bracketed = regexp.MustCompile(`[\[\(\*][^\]\)\*]*[\]\)\*]`)

// Whisper "hears" these in silence or noise.
var hallucinations = map[string]bool{
	"": true, "you": true, "thank you.": true, "thanks for watching!": true,
	"thank you for watching.": true, ".": true, "bye.": true,
}

func cleanTranscript(s string) string {
	s = strings.TrimSpace(bracketed.ReplaceAllString(s, ""))
	if hallucinations[strings.ToLower(s)] {
		return ""
	}
	return s
}

// ---- reply ---------------------------------------------------------------

type Message struct {
	Role    string `json:"role"`
	Content string `json:"content"`
}

// Normalize makes a conversation every chat template accepts (Gemma's is
// strict): one system message, then user/assistant strictly alternating and
// starting with user. Leading assistant lines (the bot's greeting) move into
// the system message; consecutive same-role messages are merged.
func Normalize(msgs []Message) []Message {
	var sys []string
	var out []Message
	for _, m := range msgs {
		switch {
		case m.Role == "system":
			sys = append(sys, m.Content)
		case m.Role == "assistant" && len(out) == 0:
			sys = append(sys, "You already said: \""+m.Content+"\"")
		case len(out) > 0 && out[len(out)-1].Role == m.Role:
			out[len(out)-1].Content += " " + m.Content
		default:
			out = append(out, m)
		}
	}
	if len(sys) > 0 {
		out = append([]Message{{Role: "system", Content: strings.Join(sys, "\n")}}, out...)
	}
	return out
}

func (b *Brain) Reply(ctx context.Context, msgs []Message) (string, error) {
	msgs = Normalize(msgs)
	in := map[string]any{
		"model": b.cfg.LLM.Model, "messages": msgs, "stream": false,
		"max_tokens": b.cfg.LLM.MaxTokens, "temperature": b.cfg.LLM.Temperature,
	}
	if b.cfg.LLM.Temperature == 0 {
		in["temperature"] = 0.8
	}
	buf, _ := json.Marshal(in)
	req, err := http.NewRequestWithContext(ctx, "POST", strings.TrimRight(b.cfg.LLM.URL, "/")+"/chat/completions", bytes.NewReader(buf))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	if b.cfg.LLM.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+b.cfg.LLM.APIKey)
	}
	res, err := b.http.Do(req)
	if err != nil {
		return "", fmt.Errorf("llm: %w", err)
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(res.Body)
	if res.StatusCode != 200 {
		return "", fmt.Errorf("llm: http %d: %s", res.StatusCode, trim(raw))
	}
	var r struct {
		Choices []struct {
			Message Message `json:"message"`
		} `json:"choices"`
	}
	if err := json.Unmarshal(raw, &r); err != nil || len(r.Choices) == 0 {
		return "", fmt.Errorf("llm: bad response: %s", trim(raw))
	}
	return CleanReply(r.Choices[0].Message.Content), nil
}

var (
	thinkBlock = regexp.MustCompile(`(?s)<think>.*?</think>`)
	stageDir   = regexp.MustCompile(`\*[^*]*\*`)
	emoji      = regexp.MustCompile(`[\x{1F000}-\x{1FAFF}\x{2600}-\x{27BF}\x{FE0F}]`)
	markdown   = regexp.MustCompile("[#_`>~]")
)

// CleanReply strips what shouldn't be spoken: reasoning, *actions*, emoji, markdown.
func CleanReply(s string) string {
	s = thinkBlock.ReplaceAllString(s, "")
	s = stageDir.ReplaceAllString(s, "")
	s = emoji.ReplaceAllString(s, "")
	s = markdown.ReplaceAllString(s, "")
	return strings.Join(strings.Fields(s), " ")
}

// ---- text to speech ------------------------------------------------------

// Speak synthesizes text and returns 8 kHz PCM16 ready for the call.
func (b *Brain) Speak(ctx context.Context, text, voice string) ([]int16, error) {
	var wav []byte
	var err error
	switch b.cfg.TTS.Provider {
	case "say":
		wav, err = b.say(ctx, text, voice)
	case "openai":
		wav, err = b.post(ctx, strings.TrimRight(b.cfg.TTS.URL, "/")+"/audio/speech", map[string]any{
			"model": b.cfg.TTS.Model, "input": text, "voice": voice, "response_format": "wav",
		})
	case "piper":
		in := map[string]any{"text": text}
		if voice != "" {
			in["voice"] = voice
		}
		wav, err = b.post(ctx, b.cfg.TTS.URL, in)
	default:
		return nil, fmt.Errorf("tts: unknown provider %q", b.cfg.TTS.Provider)
	}
	if err != nil {
		return nil, err
	}
	pcm, rate, err := audio.ParseWAV(wav)
	if err != nil {
		return nil, fmt.Errorf("tts: %w", err)
	}
	return audio.Resample(pcm, rate, audio.Rate), nil
}

func (b *Brain) say(ctx context.Context, text, voice string) ([]byte, error) {
	dir, err := os.MkdirTemp("", "botsay")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	out := filepath.Join(dir, "out.wav")
	args := []string{"-o", out, "--file-format=WAVE", "--data-format=LEI16@16000"}
	if voice != "" {
		args = append(args, "-v", voice)
	}
	args = append(args, "--", text)
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	if o, err := exec.CommandContext(ctx, "say", args...).CombinedOutput(); err != nil {
		return nil, fmt.Errorf("tts say: %v: %s", err, o)
	}
	return os.ReadFile(out)
}

func (b *Brain) post(ctx context.Context, url string, in any) ([]byte, error) {
	buf, _ := json.Marshal(in)
	req, err := http.NewRequestWithContext(ctx, "POST", url, bytes.NewReader(buf))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := b.http.Do(req)
	if err != nil {
		return nil, fmt.Errorf("tts: %w", err)
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(res.Body)
	if res.StatusCode != 200 {
		return nil, fmt.Errorf("tts: http %d: %s", res.StatusCode, trim(raw))
	}
	return raw, nil
}

func trim(b []byte) string {
	s := strings.TrimSpace(string(b))
	if len(s) > 300 {
		s = s[:300] + "…"
	}
	return s
}
