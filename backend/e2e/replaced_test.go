//go:build e2e

package e2e

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

// A second connection for the same account replaces the first, and the first
// is closed with 4001 so the client knows not to reconnect (two tabs would
// otherwise knock each other off forever).
func TestReplacedConnection(t *testing.T) {
	u := login(t, "male", []string{"mr"}, 18.52, 73.85)
	defer u.ws.CloseNow()
	_ = u.expectAny(t) // initial hello/ready

	wsURL := strings.Replace(base(), "http", "ws", 1) + "/v1/ws?token=" + u.token
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	second, _, err := websocket.Dial(ctx, wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer second.CloseNow()

	rctx, rcancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer rcancel()
	for {
		_, _, err := u.ws.Read(rctx)
		if err == nil {
			continue
		}
		if code := websocket.CloseStatus(err); code != 4001 {
			t.Fatalf("old connection closed with %v (%v), want 4001", code, err)
		}
		return
	}
}
