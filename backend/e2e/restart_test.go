//go:build e2e

package e2e

import (
	"context"
	"math/rand"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

// A connected call survives a backend restart: after both reconnect, the
// server knows the call again (reactions relay, hang-up ends it normally).
// Needs E2E_RESTART_CMD, e.g. "docker restart deploy-backend-1".
func TestCallSurvivesRestart(t *testing.T) {
	cmd := os.Getenv("E2E_RESTART_CMD")
	if cmd == "" {
		t.Skip("E2E_RESTART_CMD not set")
	}
	lat, lng := 10+rand.Float64()*20, 70+rand.Float64()*10
	boy := login(t, "male", []string{"mr"}, lat, lng)
	girl := login(t, "female", []string{"mr"}, lat, lng)

	boy.send(t, map[string]any{"type": "match.request", "want": "female"})
	boy.expect(t, "match.searching")
	time.Sleep(100 * time.Millisecond)
	girl.send(t, map[string]any{"type": "match.request", "want": "male"})
	callID := boy.expect(t, "match.found")["call_id"].(string)
	girl.expect(t, "match.found")
	boy.send(t, map[string]any{"type": "call.connected", "call_id": callID})
	boy.expect(t, "call.started")
	girl.expect(t, "call.started")

	if out, err := exec.Command("sh", "-c", cmd).CombinedOutput(); err != nil {
		t.Fatalf("restart: %v %s", err, out)
	}
	boy.ws.CloseNow()
	girl.ws.CloseNow()
	redial := func(u *user) {
		url := strings.Replace(base(), "http", "ws", 1) + "/v1/ws?token=" + u.token
		for i := 0; i < 60; i++ {
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			c, _, err := websocket.Dial(ctx, url, nil)
			cancel()
			if err == nil {
				u.ws = c
				return
			}
			time.Sleep(500 * time.Millisecond)
		}
		t.Fatal("backend did not come back")
	}
	redial(boy)
	redial(girl)
	defer boy.ws.CloseNow()
	defer girl.ws.CloseNow()
	if r := boy.expect(t, "call.resumed"); r["call_id"] != callID {
		t.Fatalf("resumed: %v", r)
	}
	boy.send(t, map[string]any{"type": "call.react", "call_id": callID, "emoji": "❤️"})
	if r := girl.expect(t, "call.react"); r["emoji"] != "❤️" {
		t.Fatalf("reaction after restart: %v", r)
	}
	time.Sleep(1100 * time.Millisecond)
	girl.send(t, map[string]any{"type": "call.end", "call_id": callID})
	if e := boy.expect(t, "call.ended"); e["duration_seconds"].(float64) < 1 {
		t.Fatalf("ended: %v", e)
	}
}
