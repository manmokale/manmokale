package ws

import (
	"context"
	"net/http"
	"time"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

// Presence is a live snapshot of activity, shown in the app ("120 online · 40 talking").
type Presence struct {
	Online    int `json:"online"`    // users with the app open (connected socket)
	Talking   int `json:"talking"`   // users currently in a call
	Searching int `json:"searching"` // users waiting for a match
}

// PresenceSource reads the current numbers from the hub, call manager and matcher.
type PresenceSource func() Presence

func (p PresenceSource) message() map[string]any {
	s := p()
	return map[string]any{"type": "presence", "online": s.Online, "talking": s.Talking, "searching": s.Searching}
}

// RunPresence pushes the snapshot to everyone whenever it changes (checked every interval).
func RunPresence(ctx context.Context, hub *Hub, src PresenceSource, every time.Duration) {
	t := time.NewTicker(every)
	defer t.Stop()
	var last Presence
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			if now := src(); now != last {
				last = now
				hub.Broadcast(src.message())
			}
		}
	}
}

// HandlePresence: GET /v1/presence (public, for the login screen).
func (p PresenceSource) HandlePresence(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "public, max-age=5")
	httpx.JSON(w, http.StatusOK, p())
}
