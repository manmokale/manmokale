package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/coder/websocket"
)

type ChatbotClient struct {
	Base string
	HTTP *http.Client
}

func NewChatbotClient(base string) *ChatbotClient {
	return &ChatbotClient{
		Base: strings.TrimRight(base, "/"),
		HTTP: &http.Client{Timeout: 30 * time.Second},
	}
}

type ChatbotPersona struct {
	ID string `json:"id"`
}

type ChatbotBot struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

type chatbotError struct {
	Status  int
	Message string
}

func (e *chatbotError) Error() string { return fmt.Sprintf("chatbot http %d: %s", e.Status, e.Message) }

func (c *ChatbotClient) do(ctx context.Context, method, path string, in, out any) error {
	var body io.Reader
	if in != nil {
		b, err := json.Marshal(in)
		if err != nil {
			return err
		}
		body = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, c.Base+path, body)
	if err != nil {
		return err
	}
	if in != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	res, err := c.HTTP.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if res.StatusCode >= 300 {
		msg := strings.TrimSpace(string(b))
		var e struct {
			Message string `json:"message"`
		}
		if json.Unmarshal(b, &e) == nil && e.Message != "" {
			msg = e.Message
		}
		return &chatbotError{Status: res.StatusCode, Message: msg}
	}
	if out != nil && len(b) > 0 {
		return json.Unmarshal(b, out)
	}
	return nil
}

func (c *ChatbotClient) GetPersona(ctx context.Context, id string) error {
	return c.do(ctx, http.MethodGet, "/api/admin/personas/"+url.PathEscape(id), nil, nil)
}

func (c *ChatbotClient) CreatePersona(ctx context.Context, prompt string) (string, error) {
	body := map[string]any{
		"role":         "Ritu",
		"default_name": "Ritu",
		"description":  "Ritu from Manmokale",
		"avatar_url":   "",
		"config": map[string]any{
			"prompt":    prompt,
			"languages": []string{"English", "Hindi", "Marathi"},
		},
	}
	var out ChatbotPersona
	if err := c.do(ctx, http.MethodPost, "/api/admin/personas", body, &out); err != nil {
		return "", err
	}
	if out.ID == "" {
		return "", errors.New("chatbot: persona created without id")
	}
	return out.ID, nil
}

func (c *ChatbotClient) ListBots(ctx context.Context, userID string) ([]ChatbotBot, error) {
	var out []ChatbotBot
	err := c.do(ctx, http.MethodGet, "/api/bots?user_id="+url.QueryEscape(userID), nil, &out)
	return out, err
}

func (c *ChatbotClient) CreateBot(ctx context.Context, userID, personaID, name, callsUser string, languages []string) (ChatbotBot, error) {
	body := map[string]any{
		"user_id":    userID,
		"persona_id": personaID,
		"name":       name,
		"calls_user": callsUser,
		"languages":  languages,
	}
	var out ChatbotBot
	err := c.do(ctx, http.MethodPost, "/api/bots", body, &out)
	return out, err
}

func (c *ChatbotClient) RecordGift(ctx context.Context, botID string, coins int64, giftID string) error {
	return c.do(ctx, http.MethodPost, "/api/admin/bots/"+url.PathEscape(botID)+"/gift",
		map[string]any{"coins": coins, "gift_id": giftID}, nil)
}

func (c *ChatbotClient) AddBotNote(ctx context.Context, botID, content string) error {
	return c.do(ctx, http.MethodPost, "/api/admin/bots/"+url.PathEscape(botID)+"/note",
		map[string]any{"content": content}, nil)
}

func (c *ChatbotClient) GetBotState(ctx context.Context, botID string) (mood string, affinity int, err error) {
	var out struct {
		Bot struct {
			Mood     string `json:"mood"`
			Affinity int    `json:"affinity"`
		} `json:"bot"`
	}
	if err := c.do(ctx, http.MethodGet, "/api/admin/bots/"+url.PathEscape(botID), nil, &out); err != nil {
		return "", 0, err
	}
	return out.Bot.Mood, out.Bot.Affinity, nil
}

func (c *ChatbotClient) wsURL() string {
	base := c.Base
	switch {
	case strings.HasPrefix(base, "https://"):
		base = "wss://" + strings.TrimPrefix(base, "https://")
	case strings.HasPrefix(base, "http://"):
		base = "ws://" + strings.TrimPrefix(base, "http://")
	}
	return base + "/ws/chat"
}

type chatFrame struct {
	Type           string          `json:"type"`
	ConversationID string          `json:"conversation_id"`
	Delta          string          `json:"delta"`
	Message        json.RawMessage `json:"message"`
	Code           string          `json:"code"`
}

// Reply sends text to a chatbot bot over /ws/chat and returns the final reply.
func (c *ChatbotClient) Reply(ctx context.Context, userID, botID, text string, languages []string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Minute)
	defer cancel()

	conn, _, err := websocket.Dial(ctx, c.wsURL(), nil)
	if err != nil {
		return "", fmt.Errorf("chatbot ws dial: %w", err)
	}
	defer conn.CloseNow()
	conn.SetReadLimit(1 << 20)

	write := func(v any) error {
		b, err := json.Marshal(v)
		if err != nil {
			return err
		}
		wctx, wcancel := context.WithTimeout(ctx, 10*time.Second)
		defer wcancel()
		return conn.Write(wctx, websocket.MessageText, b)
	}

	start := map[string]any{"type": "start", "user_id": userID, "bot_id": botID}
	if len(languages) > 0 {
		start["languages"] = languages
	}
	if err := write(start); err != nil {
		return "", err
	}

	readFrame := func() (chatFrame, error) {
		_, data, err := conn.Read(ctx)
		if err != nil {
			return chatFrame{}, err
		}
		var f chatFrame
		if err := json.Unmarshal(data, &f); err != nil {
			return chatFrame{}, err
		}
		return f, nil
	}

	var convID string
	for convID == "" {
		f, err := readFrame()
		if err != nil {
			return "", err
		}
		switch f.Type {
		case "started":
			convID = f.ConversationID
		case "error":
			return "", fmt.Errorf("chatbot start: %s", frameError(f))
		}
	}

	if err := write(map[string]any{
		"type":            "user_message",
		"user_id":         userID,
		"bot_id":          botID,
		"conversation_id": convID,
		"text":            text,
		"client_msg_id":   fmt.Sprintf("bridge-%d", time.Now().UnixNano()),
	}); err != nil {
		return "", err
	}

	var out strings.Builder
	for {
		f, err := readFrame()
		if err != nil {
			return "", err
		}
		switch f.Type {
		case "token":
			out.WriteString(f.Delta)
		case "message_done":
			var m struct {
				Content string `json:"content"`
			}
			if len(f.Message) > 0 && json.Unmarshal(f.Message, &m) == nil && m.Content != "" {
				return m.Content, nil
			}
			return out.String(), nil
		case "stopped":
			return out.String(), errors.New("chatbot reply stopped")
		case "error":
			return "", fmt.Errorf("chatbot reply: %s", frameError(f))
		}
	}
}

func frameError(f chatFrame) string {
	if len(f.Message) > 0 {
		var s string
		if json.Unmarshal(f.Message, &s) == nil && s != "" {
			return s
		}
	}
	if f.Code != "" {
		return f.Code
	}
	return "unknown error"
}
