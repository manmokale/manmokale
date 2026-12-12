// Package api is the small part of the Manmokale REST API a bot needs.
package api

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

type Client struct {
	Base string
	HTTP *http.Client
}

func New(base string) *Client {
	return &Client{Base: base, HTTP: &http.Client{Timeout: 15 * time.Second}}
}

type Profile struct {
	DisplayName string   `json:"display_name"`
	Gender      string   `json:"gender"`
	BirthYear   int      `json:"birth_year"`
	UILanguage  string   `json:"ui_language"`
	Languages   []string `json:"languages"`
}

type Error struct {
	Status int
	Body   string
}

func (e *Error) Error() string { return fmt.Sprintf("http %d: %s", e.Status, e.Body) }

func (c *Client) do(ctx context.Context, method, path, token string, in, out any) error {
	var body io.Reader
	if in != nil {
		b, _ := json.Marshal(in)
		body = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, c.Base+path, body)
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "manmokale-bots/1")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	res, err := c.HTTP.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if res.StatusCode >= 300 {
		return &Error{res.StatusCode, strings.TrimSpace(string(b))}
	}
	if out != nil && len(b) > 0 {
		return json.Unmarshal(b, out)
	}
	return nil
}

// LoginDevOTP logs in with the code the server returns in dev OTP mode.
func (c *Client) LoginDevOTP(ctx context.Context, phone string) (string, error) {
	var r struct {
		DevCode string `json:"dev_code"`
	}
	if err := c.do(ctx, "POST", "/v1/auth/otp/request", "", map[string]string{"phone": phone}, &r); err != nil {
		return "", err
	}
	if r.DevCode == "" {
		return "", fmt.Errorf("server is not in OTP dev mode: put a token for %s in the accounts file", phone)
	}
	var v struct {
		Token string `json:"token"`
	}
	if err := c.do(ctx, "POST", "/v1/auth/otp/verify", "", map[string]string{"phone": phone, "code": r.DevCode}, &v); err != nil {
		return "", err
	}
	return v.Token, nil
}

func (c *Client) Me(ctx context.Context, token string) error {
	return c.do(ctx, "GET", "/v1/me", token, nil, nil)
}

func (c *Client) UpdateProfile(ctx context.Context, token string, p Profile) error {
	return c.do(ctx, "PUT", "/v1/me", token, p, nil)
}

func (c *Client) UpdateLocation(ctx context.Context, token string, lat, lng float64) error {
	return c.do(ctx, "PUT", "/v1/me/location", token, map[string]float64{"lat": lat, "lng": lng}, nil)
}

// WSURL is the realtime endpoint for a token.
func (c *Client) WSURL(token string) string {
	base := c.Base
	switch {
	case strings.HasPrefix(base, "https://"):
		base = "wss://" + strings.TrimPrefix(base, "https://")
	case strings.HasPrefix(base, "http://"):
		base = "ws://" + strings.TrimPrefix(base, "http://")
	}
	return base + "/v1/ws?token=" + url.QueryEscape(token)
}
