// Package config loads the bot runner settings and the bot accounts.
package config

import (
	"fmt"
	"os"
	"strings"
	"time"

	"gopkg.in/yaml.v3"
)

type Config struct {
	// Server is the Manmokale backend, e.g. https://manmokale.zshala.com.
	Server       string `yaml:"server"`
	AccountsFile string `yaml:"accounts_file"`
	// TokenCache stores login tokens so restarts don't need a new OTP.
	TokenCache string `yaml:"token_cache"`

	STT  STT  `yaml:"stt"`
	LLM  LLM  `yaml:"llm"`
	TTS  TTS  `yaml:"tts"`
	Talk Talk `yaml:"talk"`
}

// STT is a whisper.cpp server (`whisper-server -m model.bin --port 8178`).
type STT struct {
	URL string `yaml:"url"` // http://127.0.0.1:8178/inference
}

// LLM is any OpenAI-compatible chat endpoint: llama.cpp `llama-server`,
// Ollama (http://127.0.0.1:11434/v1), LM Studio, vLLM...
type LLM struct {
	URL         string        `yaml:"url"` // base URL ending in /v1
	Model       string        `yaml:"model"`
	APIKey      string        `yaml:"api_key"`
	MaxTokens   int           `yaml:"max_tokens"`
	Temperature float64       `yaml:"temperature"`
	Timeout     time.Duration `yaml:"timeout"`
}

// TTS picks a local speech engine.
//
//	say:    macOS `say` (development; no setup)
//	openai: POST {url}/audio/speech (Kokoro-FastAPI, openedai-speech, ...)
//	piper:  POST {url} {"text": ...} -> WAV (piper http server)
type TTS struct {
	Provider string            `yaml:"provider"`
	URL      string            `yaml:"url"`
	Model    string            `yaml:"model"`
	Voices   map[string]string `yaml:"voices"` // talk language -> voice
	Voice    string            `yaml:"voice"`  // fallback voice
}

type Talk struct {
	// End of a user's turn: this much silence after speech.
	SilenceMs int `yaml:"silence_ms"`
	// Shorter sounds (coughs, clicks) are ignored.
	MinSpeechMs int `yaml:"min_speech_ms"`
	// Minimum RMS (int16 scale) counted as speech; the noise floor adapts above it.
	VADThreshold float64 `yaml:"vad_threshold"`
	// The bot says goodbye and hangs up after this long.
	MaxCall time.Duration `yaml:"max_call"`
	// ...or when the other person has said nothing for this long.
	IdleHangup time.Duration `yaml:"idle_hangup"`
	// Pause between calls before searching again.
	RestBetweenCalls time.Duration `yaml:"rest_between_calls"`
	// Remembered turns (user+bot) sent to the LLM.
	HistoryTurns int `yaml:"history_turns"`
	// Spoken first on every call, per talk language. {name} is replaced.
	// The bot always says it is an AI; an empty map uses the built-in lines.
	Disclosure map[string]string `yaml:"disclosure"`
}

// Account is one bot: an app account plus its persona.
type Account struct {
	// Login: a token, or a phone number (needs the server's dev OTP mode).
	Phone string `yaml:"phone"`
	Token string `yaml:"token"`

	Name       string   `yaml:"name"`
	BirthYear  int      `yaml:"birth_year"`
	Languages  []string `yaml:"languages"`
	UILanguage string   `yaml:"ui_language"`
	// Who the bot accepts calls from: male | female | any. Default male,
	// which also keeps bots from matching each other.
	Want string   `yaml:"want"`
	Lat  *float64 `yaml:"lat"`
	Lng  *float64 `yaml:"lng"`

	// Persona: who she is, how she talks. Appended to the base prompt.
	Persona  string            `yaml:"persona"`
	Greeting map[string]string `yaml:"greeting"` // per language, after the disclosure
	Voices   map[string]string `yaml:"voices"`   // per language, overrides tts.voices
}

func (a Account) ID() string {
	if a.Phone != "" {
		return a.Phone
	}
	return a.Name
}

func Load(path string) (*Config, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	c := &Config{}
	if err := yaml.Unmarshal(b, c); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	if v := os.Getenv("BOTS_SERVER"); v != "" {
		c.Server = v
	}
	c.Server = strings.TrimRight(c.Server, "/")
	if c.Server == "" {
		return nil, fmt.Errorf("server is required")
	}
	def(&c.AccountsFile, "accounts.yaml")
	def(&c.TokenCache, ".tokens.json")
	def(&c.TTS.Provider, "say")
	if c.LLM.MaxTokens == 0 {
		c.LLM.MaxTokens = 120
	}
	if c.LLM.Timeout == 0 {
		c.LLM.Timeout = 30 * time.Second
	}
	t := &c.Talk
	defInt(&t.SilenceMs, 700)
	defInt(&t.MinSpeechMs, 350)
	defInt(&t.HistoryTurns, 12)
	if t.VADThreshold == 0 {
		t.VADThreshold = 500
	}
	defDur(&t.MaxCall, 15*time.Minute)
	defDur(&t.IdleHangup, 45*time.Second)
	defDur(&t.RestBetweenCalls, 5*time.Second)
	return c, nil
}

func LoadAccounts(path string) ([]Account, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var f struct {
		Accounts []Account `yaml:"accounts"`
	}
	if err := yaml.Unmarshal(b, &f); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	for i := range f.Accounts {
		a := &f.Accounts[i]
		if a.Name == "" || (a.Phone == "" && a.Token == "") {
			return nil, fmt.Errorf("account %d: name and phone (or token) are required", i+1)
		}
		if len(a.Languages) == 0 {
			a.Languages = []string{"en"}
		}
		def(&a.UILanguage, "en")
		def(&a.Want, "male")
		if a.BirthYear == 0 {
			a.BirthYear = 2000
		}
	}
	return f.Accounts, nil
}

func def(s *string, v string) {
	if *s == "" {
		*s = v
	}
}

func defInt(n *int, v int) {
	if *n == 0 {
		*n = v
	}
}

func defDur(d *time.Duration, v time.Duration) {
	if *d == 0 {
		*d = v
	}
}
