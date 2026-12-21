package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

type ManmokaleClient struct {
	Base  string
	Token string
	HTTP  *http.Client
}

func NewManmokaleClient(base, token string) *ManmokaleClient {
	return &ManmokaleClient{
		Base:  strings.TrimRight(base, "/"),
		Token: token,
		HTTP:  &http.Client{Timeout: 20 * time.Second},
	}
}

type Me struct {
	ID          string   `json:"id"`
	DisplayName string   `json:"display_name"`
	Gender      string   `json:"gender"`
	Languages   []string `json:"languages"`
}

type Person struct {
	ID          string    `json:"id"`
	DisplayName string    `json:"display_name"`
	Gender      string    `json:"gender"`
	Age         int       `json:"age"`
	Languages   []string  `json:"languages"`
	Bio         string    `json:"bio"`
	Online      bool      `json:"online"`
	Available   bool      `json:"available"`
	Friend      bool      `json:"friend"`
	Public      bool      `json:"public"`
	JoinedAt    time.Time `json:"joined_at"`
}

type Gift struct {
	GiftID string `json:"gift_id"`
	Emoji  string `json:"emoji"`
	Price  int64  `json:"price"`
	Net    int64  `json:"net"`
}

type Message struct {
	ID        int64           `json:"id"`
	From      string          `json:"from"`
	To        string          `json:"to"`
	Body      string          `json:"body"`
	CreatedAt time.Time       `json:"created_at"`
	ReadAt    *time.Time      `json:"read_at,omitempty"`
	Gift      json.RawMessage `json:"gift,omitempty"`
	Media     json.RawMessage `json:"media,omitempty"`
}

func (m *Message) GiftInfo() (Gift, bool) {
	if len(m.Gift) == 0 || string(m.Gift) == "null" {
		return Gift{}, false
	}
	var g Gift
	if json.Unmarshal(m.Gift, &g) != nil || g.GiftID == "" {
		return Gift{}, false
	}
	return g, true
}

type Friend struct {
	Person
	Online      bool      `json:"online"`
	CallsOpen   bool      `json:"calls_open"`
	Since       time.Time `json:"since"`
	LastMessage *Message  `json:"last_message,omitempty"`
	Unread      int       `json:"unread"`
}

type FriendRequest struct {
	User Person    `json:"user"`
	At   time.Time `json:"at"`
}

type FriendsList struct {
	CallsOpen bool            `json:"calls_open"`
	Friends   []Friend        `json:"friends"`
	Incoming  []FriendRequest `json:"incoming"`
	Outgoing  []FriendRequest `json:"outgoing"`
}

type Event struct {
	Type    string   `json:"type"`
	Message *Message `json:"message"`
	From    *Person  `json:"from"`
	Friend  *Person  `json:"friend"`
	UserID  string   `json:"user_id"`
	Code    string   `json:"code"`
	Online  int      `json:"online"`
	Talking int      `json:"talking"`
}

type APIError struct {
	Status int
	Body   string
}

func (e *APIError) Error() string { return fmt.Sprintf("http %d: %s", e.Status, e.Body) }

func (c *ManmokaleClient) do(ctx context.Context, method, path string, in, out any) error {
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
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "manmokale-bridge/1")
	if c.Token != "" {
		req.Header.Set("Authorization", "Bearer "+c.Token)
	}
	res, err := c.HTTP.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if res.StatusCode >= 300 {
		return &APIError{Status: res.StatusCode, Body: strings.TrimSpace(string(b))}
	}
	if out != nil && len(b) > 0 {
		return json.Unmarshal(b, out)
	}
	return nil
}

func (c *ManmokaleClient) Me(ctx context.Context) (Me, error) {
	var me Me
	err := c.do(ctx, http.MethodGet, "/v1/me", nil, &me)
	return me, err
}

func (c *ManmokaleClient) Friends(ctx context.Context) (FriendsList, error) {
	var out FriendsList
	err := c.do(ctx, http.MethodGet, "/v1/friends", nil, &out)
	return out, err
}

func (c *ManmokaleClient) NewPeople(ctx context.Context) ([]Person, error) {
	var out struct {
		People []Person `json:"people"`
	}
	err := c.do(ctx, http.MethodGet, "/v1/people/new", nil, &out)
	return out.People, err
}

func (c *ManmokaleClient) FriendStatus(ctx context.Context, userID string) (string, error) {
	var out struct {
		Status string `json:"status"`
	}
	err := c.do(ctx, http.MethodGet, "/v1/friends/"+url.PathEscape(userID), nil, &out)
	return out.Status, err
}

func (c *ManmokaleClient) RequestFriend(ctx context.Context, userID string) (string, error) {
	var out struct {
		Status string `json:"status"`
	}
	err := c.do(ctx, http.MethodPost, "/v1/friends/"+url.PathEscape(userID), nil, &out)
	return out.Status, err
}

func (c *ManmokaleClient) AcceptFriend(ctx context.Context, userID string) (string, error) {
	var out struct {
		Status string `json:"status"`
	}
	err := c.do(ctx, http.MethodPost, "/v1/friends/"+url.PathEscape(userID)+"/accept", nil, &out)
	return out.Status, err
}

func (c *ManmokaleClient) SendMessage(ctx context.Context, friendID, body string) (Message, error) {
	var out Message
	err := c.do(ctx, http.MethodPost, "/v1/chats/"+url.PathEscape(friendID)+"/messages", map[string]string{"body": body}, &out)
	return out, err
}

func (c *ManmokaleClient) MarkRead(ctx context.Context, friendID string) error {
	return c.do(ctx, http.MethodPost, "/v1/chats/"+url.PathEscape(friendID)+"/read", nil, nil)
}

// SendVoice uploads an Ogg/Opus voice note as chat media. price is in paise
// (0 = free); Manmokale only allows its configured media prices.
func (c *ManmokaleClient) SendVoice(ctx context.Context, friendID string, audio []byte, durationMS int, price int64) (Message, error) {
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	_ = mw.WriteField("kind", "voice")
	_ = mw.WriteField("price", strconv.FormatInt(price, 10))
	_ = mw.WriteField("duration_ms", strconv.Itoa(durationMS))
	fw, err := mw.CreateFormFile("file", "voice.ogg")
	if err != nil {
		return Message{}, err
	}
	if _, err := fw.Write(audio); err != nil {
		return Message{}, err
	}
	if err := mw.Close(); err != nil {
		return Message{}, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost,
		c.Base+"/v1/chats/"+url.PathEscape(friendID)+"/media", &body)
	if err != nil {
		return Message{}, err
	}
	req.Header.Set("Content-Type", mw.FormDataContentType())
	req.Header.Set("User-Agent", "manmokale-bridge/1")
	if c.Token != "" {
		req.Header.Set("Authorization", "Bearer "+c.Token)
	}
	res, err := c.HTTP.Do(req)
	if err != nil {
		return Message{}, err
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if res.StatusCode >= 300 {
		return Message{}, &APIError{Status: res.StatusCode, Body: strings.TrimSpace(string(b))}
	}
	var out Message
	if len(b) > 0 {
		_ = json.Unmarshal(b, &out)
	}
	return out, nil
}

func (c *ManmokaleClient) WSURL() string {
	base := c.Base
	switch {
	case strings.HasPrefix(base, "https://"):
		base = "wss://" + strings.TrimPrefix(base, "https://")
	case strings.HasPrefix(base, "http://"):
		base = "ws://" + strings.TrimPrefix(base, "http://")
	}
	return base + "/v1/ws?token=" + url.QueryEscape(c.Token)
}
