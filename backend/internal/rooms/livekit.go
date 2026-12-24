package rooms

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// LiveKit talks to the LiveKit server that carries the rooms' audio: it signs
// join tokens for the app and calls the RoomService API (Twirp over HTTP with
// JSON) to see who is in a room, change who may speak, remove people and
// close rooms.
type LiveKit struct {
	URL       string // what the app connects to, e.g. wss://rooms.preetoo.com
	APIURL    string // what the backend calls, e.g. http://livekit:7880
	APIKey    string
	APISecret string
	HTTP      *http.Client
}

// ErrLiveKitNotFound: LiveKit has no such room or participant (not connected).
var ErrLiveKitNotFound = errors.New("livekit: not found")

// grant is LiveKit's "video" claim: what a token allows.
type grant struct {
	Room           string   `json:"room,omitempty"`
	RoomJoin       bool     `json:"roomJoin,omitempty"`
	RoomAdmin      bool     `json:"roomAdmin,omitempty"`
	RoomCreate     bool     `json:"roomCreate,omitempty"`
	RoomList       bool     `json:"roomList,omitempty"`
	CanPublish     *bool    `json:"canPublish,omitempty"`
	CanSubscribe   *bool    `json:"canSubscribe,omitempty"`
	CanPublishData *bool    `json:"canPublishData,omitempty"`
	Sources        []string `json:"canPublishSources,omitempty"`
}

type claims struct {
	jwt.RegisteredClaims
	Name  string `json:"name,omitempty"`
	Video grant  `json:"video"`
}

func yes(b bool) *bool { return &b }

func (lk *LiveKit) sign(c claims, ttl time.Duration) (string, error) {
	now := time.Now()
	c.Issuer = lk.APIKey
	c.NotBefore = jwt.NewNumericDate(now.Add(-10 * time.Second))
	c.ExpiresAt = jwt.NewNumericDate(now.Add(ttl))
	return jwt.NewWithClaims(jwt.SigningMethodHS256, c).SignedString([]byte(lk.APISecret))
}

// JoinToken lets user (identity = user id) into room, with mic and camera
// only if speak.
// Valid for a few hours: LiveKit only checks it when connecting.
func (lk *LiveKit) JoinToken(room, userID, name string, speak bool) (string, error) {
	return lk.sign(claims{
		RegisteredClaims: jwt.RegisteredClaims{Subject: userID},
		Name:             name,
		Video: grant{Room: room, RoomJoin: true, CanPublish: yes(speak), CanSubscribe: yes(true),
			CanPublishData: yes(true), Sources: []string{"microphone", "camera"}},
	}, 6*time.Hour)
}

func (lk *LiveKit) apiURL() string {
	u := lk.APIURL
	if u == "" {
		u = strings.Replace(strings.Replace(lk.URL, "wss://", "https://", 1), "ws://", "http://", 1)
	}
	return strings.TrimRight(u, "/")
}

// call posts one RoomService request as the room's admin.
func (lk *LiveKit) call(ctx context.Context, method, room string, in, out any) error {
	tok, err := lk.sign(claims{Video: grant{Room: room, RoomAdmin: true, RoomCreate: true, RoomList: true}}, time.Minute)
	if err != nil {
		return err
	}
	body, _ := json.Marshal(in)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost,
		lk.apiURL()+"/twirp/livekit.RoomService/"+method, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+tok)
	client := lk.HTTP
	if client == nil {
		client = &http.Client{Timeout: 10 * time.Second}
	}
	res, err := client.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if res.StatusCode == http.StatusNotFound || bytes.Contains(data, []byte(`"code":"not_found"`)) {
		return ErrLiveKitNotFound
	}
	if res.StatusCode >= 300 {
		return fmt.Errorf("livekit %s: %d %s", method, res.StatusCode, bytes.TrimSpace(data))
	}
	if out != nil {
		return json.Unmarshal(data, out)
	}
	return nil
}

// Participants is who LiveKit has in room now (identities = user ids). A room
// LiveKit doesn't know (nobody has connected yet) has nobody.
func (lk *LiveKit) Participants(ctx context.Context, room string) (map[string]bool, error) {
	var out struct {
		Participants []struct {
			Identity string `json:"identity"`
		} `json:"participants"`
	}
	err := lk.call(ctx, "ListParticipants", room, map[string]string{"room": room}, &out)
	if errors.Is(err, ErrLiveKitNotFound) {
		return map[string]bool{}, nil
	}
	if err != nil {
		return nil, err
	}
	in := make(map[string]bool, len(out.Participants))
	for _, p := range out.Participants {
		in[p.Identity] = true
	}
	return in, nil
}

// SetSpeaker lets a connected participant speak or not. Not connected is
// fine: their next join token carries the right permission.
func (lk *LiveKit) SetSpeaker(ctx context.Context, room, userID string, speak bool) error {
	err := lk.call(ctx, "UpdateParticipant", room, map[string]any{
		"room": room, "identity": userID,
		"permission": map[string]any{"canSubscribe": true, "canPublish": speak, "canPublishData": true,
			"canPublishSources": []string{"MICROPHONE", "CAMERA"}},
	}, nil)
	if errors.Is(err, ErrLiveKitNotFound) {
		return nil
	}
	return err
}

// Remove disconnects a participant (not connected is fine).
func (lk *LiveKit) Remove(ctx context.Context, room, userID string) error {
	err := lk.call(ctx, "RemoveParticipant", room, map[string]string{"room": room, "identity": userID}, nil)
	if errors.Is(err, ErrLiveKitNotFound) {
		return nil
	}
	return err
}

// Close ends the room in LiveKit, disconnecting everyone.
func (lk *LiveKit) Close(ctx context.Context, room string) error {
	err := lk.call(ctx, "DeleteRoom", room, map[string]string{"room": room}, nil)
	if errors.Is(err, ErrLiveKitNotFound) {
		return nil
	}
	return err
}
