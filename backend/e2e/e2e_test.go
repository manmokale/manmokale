//go:build e2e

// End-to-end test against a running server:
//
//	BASE_URL=http://localhost:8080 go test -tags e2e ./e2e/ -v
package e2e

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"math/rand"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
)

func base() string {
	if v := os.Getenv("BASE_URL"); v != "" {
		return v
	}
	return "http://localhost:8080"
}

func call(t *testing.T, method, path, token string, body, out any) int {
	t.Helper()
	var buf bytes.Buffer
	if body != nil {
		_ = json.NewEncoder(&buf).Encode(body)
	}
	req, _ := http.NewRequest(method, base()+path, &buf)
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if out != nil {
		_ = json.NewDecoder(res.Body).Decode(out)
	}
	return res.StatusCode
}

// setPublic switches u's public profile on or off (new accounts start public).
func setPublic(t *testing.T, u *user, on bool) {
	t.Helper()
	if c := call(t, "PUT", "/v1/me/talk", u.token, map[string]any{"public_profile": on, "rate_per_minute": 0}, nil); c != 200 {
		t.Fatalf("set public %v: %d", on, c)
	}
}

type user struct {
	id, token string
	ws        *websocket.Conn
}

func login(t *testing.T, gender string, langs []string, lat, lng float64) *user {
	t.Helper()
	phone := fmt.Sprintf("9%09d", rand.Intn(1_000_000_000))
	var otp struct {
		DevCode string `json:"dev_code"`
	}
	if c := call(t, "POST", "/v1/auth/otp/request", "", map[string]string{"phone": phone}, &otp); c != 200 || otp.DevCode == "" {
		t.Fatalf("otp request: %d (is dev_mode on?)", c)
	}
	var v struct {
		Token string `json:"token"`
		User  struct {
			ID string `json:"id"`
		} `json:"user"`
	}
	if c := call(t, "POST", "/v1/auth/otp/verify", "", map[string]string{"phone": phone, "code": otp.DevCode}, &v); c != 200 {
		t.Fatalf("verify: %d", c)
	}
	u := &user{id: v.User.ID, token: v.Token}
	var me map[string]any
	if c := call(t, "PUT", "/v1/me", u.token, map[string]any{
		"display_name": "Test " + gender, "gender": gender, "birth_year": 1998, "ui_language": "mr", "languages": langs,
	}, &me); c != 200 || me["profile_complete"] != true {
		t.Fatalf("update profile: %d %v", c, me)
	}
	if c := call(t, "PUT", "/v1/me/location", u.token, map[string]float64{"lat": lat, "lng": lng}, nil); c != 204 {
		t.Fatalf("location: %d", c)
	}
	wsURL := strings.Replace(base(), "http", "ws", 1) + "/v1/ws?token=" + u.token
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	conn, _, err := websocket.Dial(ctx, wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	u.ws = conn
	return u
}

func (u *user) send(t *testing.T, m map[string]any) {
	t.Helper()
	if err := wsjson.Write(context.Background(), u.ws, m); err != nil {
		t.Fatal(err)
	}
}

func (u *user) expectAny(t *testing.T) map[string]any {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	var m map[string]any
	if err := wsjson.Read(ctx, u.ws, &m); err != nil {
		t.Fatal(err)
	}
	return m
}

// expect reads messages until one of the given type arrives.
func (u *user) expect(t *testing.T, typ string) map[string]any {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	for {
		var m map[string]any
		if err := wsjson.Read(ctx, u.ws, &m); err != nil {
			t.Fatalf("waiting for %s: %v", typ, err)
		}
		if m["type"] == typ {
			return m
		}
		if m["type"] == "match.error" || m["type"] == "error" {
			t.Fatalf("waiting for %s, got %v", typ, m)
		}
	}
}

func TestI18n(t *testing.T) {
	var s struct {
		Lang    string            `json:"lang"`
		Strings map[string]string `json:"strings"`
	}
	call(t, "GET", "/v1/i18n/strings/mr", "", nil, &s)
	if s.Lang != "mr" || s.Strings["app_name"] != "Preetoo" {
		t.Fatalf("bad mr strings: %v", s.Lang)
	}
	call(t, "GET", "/v1/i18n/strings/xx", "", nil, &s)
	if s.Lang != "en" {
		t.Fatalf("unknown lang should fall back to en")
	}
}

func TestMatchCallAndStats(t *testing.T) {
	// Use a random spot so parallel/old test users don't interfere.
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	boy := login(t, "male", []string{"mr", "hi"}, lat, lng)
	girl := login(t, "female", []string{"hi"}, lat+0.01, lng)
	defer boy.ws.CloseNow()
	defer girl.ws.CloseNow()

	boy.send(t, map[string]any{"type": "match.request", "want": "female", "languages": []string{"mr", "hi"}})
	boy.expect(t, "match.searching")
	time.Sleep(100 * time.Millisecond)
	girl.send(t, map[string]any{"type": "match.request", "want": "male"})

	fb := boy.expect(t, "match.found")
	fg := girl.expect(t, "match.found")
	callID := fb["call_id"].(string)
	if fb["role"] != "caller" || fg["role"] != "callee" || fg["call_id"] != callID {
		t.Fatalf("bad roles: %v / %v", fb, fg)
	}
	if langs := fb["common_languages"].([]any); len(langs) != 1 || langs[0] != "hi" {
		t.Fatalf("common languages: %v", langs)
	}
	if peer := fb["peer"].(map[string]any); peer["id"] != girl.id {
		t.Fatalf("wrong peer %v", peer)
	}

	boy.send(t, map[string]any{"type": "signal", "call_id": callID, "data": map[string]any{"sdp": "offer"}})
	if sig := girl.expect(t, "signal"); sig["data"].(map[string]any)["sdp"] != "offer" {
		t.Fatalf("signal not relayed: %v", sig)
	}

	boy.send(t, map[string]any{"type": "call.connected", "call_id": callID})
	boy.expect(t, "call.started")
	girl.expect(t, "call.started")

	// Emoji reactions reach the other person; anything off the list is dropped.
	boy.send(t, map[string]any{"type": "call.react", "call_id": callID, "emoji": "❤️"})
	if r := girl.expect(t, "call.react"); r["emoji"] != "❤️" || r["call_id"] != callID {
		t.Fatalf("reaction not relayed: %v", r)
	}
	boy.send(t, map[string]any{"type": "call.react", "call_id": callID, "emoji": "call me at 98..."})
	boy.send(t, map[string]any{"type": "call.react", "call_id": callID, "emoji": "😘"})
	if r := girl.expect(t, "call.react"); r["emoji"] != "😘" {
		t.Fatalf("free text relayed as a reaction: %v", r)
	}

	time.Sleep(2100 * time.Millisecond)
	girl.send(t, map[string]any{"type": "call.end", "call_id": callID})
	eb := boy.expect(t, "call.ended")
	eg := girl.expect(t, "call.ended")
	if eb["duration_seconds"].(float64) < 2 || eg["ended_by_me"] != true || eb["ended_by_me"] != false {
		t.Fatalf("bad end: %v / %v", eb, eg)
	}

	var st struct {
		Stats struct {
			TotalSeconds int `json:"total_seconds"`
			CallsCount   int `json:"calls_count"`
		} `json:"stats"`
		Earner *struct {
			Eligible bool `json:"eligible"`
		} `json:"earner"`
	}
	call(t, "GET", "/v1/me/stats", girl.token, nil, &st)
	if st.Stats.CallsCount != 1 || st.Stats.TotalSeconds < 2 || st.Earner == nil || st.Earner.Eligible {
		t.Fatalf("girl stats: %+v", st)
	}

	// Recent partners rank last but aren't held back: with nobody else
	// compatible (unique languages), the same two match again right away.
	boy.send(t, map[string]any{"type": "match.request", "want": "female"})
	girl.send(t, map[string]any{"type": "match.request", "want": "male"})
	boy.expect(t, "match.searching")
	boy.expect(t, "match.found")
	girl.expect(t, "match.found")
}

func TestBlockAndReport(t *testing.T) {
	a := login(t, "male", []string{"en"}, 1, 1)
	b := login(t, "female", []string{"en"}, 1, 1)
	defer a.ws.CloseNow()
	defer b.ws.CloseNow()
	if c := call(t, "POST", "/v1/users/"+b.id+"/block", a.token, nil, nil); c != 204 {
		t.Fatalf("block: %d", c)
	}
	if c := call(t, "POST", "/v1/users/"+b.id+"/report", a.token, map[string]string{"reason": "spam"}, nil); c != 204 {
		t.Fatalf("report: %d", c)
	}
}
