package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"
)

type SarvamTTS struct {
	BaseURL string
	APIKey  string
	Model   string
	Speaker string
	Client  *http.Client
}

func NewSarvamTTS(baseURL, apiKey, model, speaker string) *SarvamTTS {
	return &SarvamTTS{
		BaseURL: strings.TrimRight(baseURL, "/"),
		APIKey:  apiKey,
		Model:   model,
		Speaker: speaker,
		Client:  &http.Client{Timeout: 60 * time.Second},
	}
}

// Synthesize returns Ogg/Opus audio for text in the given BCP-47 language.
func (s *SarvamTTS) Synthesize(ctx context.Context, text, languageCode string) ([]byte, error) {
	if s.APIKey == "" {
		return nil, fmt.Errorf("sarvam tts: SARVAM_API_KEY is not set")
	}
	body, err := json.Marshal(map[string]any{
		"text":               text,
		"language_code":      languageCode,
		"model":              s.Model,
		"speaker":            s.Speaker,
		"speech_sample_rate": 24000,
		"output_audio_codec": "opus",
	})
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.BaseURL+"/text-to-speech", bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("api-subscription-key", s.APIKey)
	req.Header.Set("Authorization", "Bearer "+s.APIKey)
	resp, err := s.Client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("sarvam tts: %s: %s", resp.Status, strings.TrimSpace(string(b)))
	}
	var out struct {
		Audios []string `json:"audios"`
	}
	if err := json.Unmarshal(b, &out); err != nil {
		return nil, fmt.Errorf("sarvam tts: bad response: %w", err)
	}
	if len(out.Audios) == 0 {
		return nil, fmt.Errorf("sarvam tts: empty audio")
	}
	return base64.StdEncoding.DecodeString(out.Audios[0])
}

// oggDurationMS reads the last granule position of an Ogg Opus stream.
func oggDurationMS(data []byte) int {
	i := 0
	var lastGranule uint64
	for i+27 <= len(data) {
		if string(data[i:i+4]) != "OggS" {
			break
		}
		granule := binary.LittleEndian.Uint64(data[i+6 : i+14])
		nseg := int(data[i+26])
		if i+27+nseg > len(data) {
			break
		}
		bodyLen := 0
		for j := 0; j < nseg; j++ {
			bodyLen += int(data[i+27+j])
		}
		if granule != ^uint64(0) {
			lastGranule = granule
		}
		i += 27 + nseg + bodyLen
	}
	if lastGranule == 0 {
		return 0
	}
	return int(lastGranule * 1000 / 48000)
}
