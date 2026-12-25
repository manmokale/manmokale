// Package ws is the realtime channel: match requests, WebRTC signaling and call events.
package ws

import (
	"encoding/json"
	"log/slog"
	"sync"
	"sync/atomic"
)

// StatusReplaced closes a connection that another tab or device replaced.
// Clients must not reconnect on it, or two tabs knock each other off forever.
const StatusReplaced = 4001

type client struct {
	userID   string
	send     chan []byte
	done     chan struct{}
	once     sync.Once
	replaced atomic.Bool
}

func (c *client) close() { c.once.Do(func() { close(c.done) }) }

// Hub tracks one live connection per user. A new connection replaces the old one.
type Hub struct {
	mu    sync.RWMutex
	conns map[string]*client
}

func NewHub() *Hub { return &Hub{conns: map[string]*client{}} }

func (h *Hub) register(c *client) {
	h.mu.Lock()
	old := h.conns[c.userID]
	h.conns[c.userID] = c
	h.mu.Unlock()
	if old != nil {
		old.replaced.Store(true)
		old.close()
	}
}

// unregister removes c if it is still the user's current connection.
func (h *Hub) unregister(c *client) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.conns[c.userID] == c {
		delete(h.conns, c.userID)
		return true
	}
	return false
}

// IsOnline reports whether the user has a live connection.
func (h *Hub) IsOnline(userID string) bool {
	h.mu.RLock()
	defer h.mu.RUnlock()
	_, ok := h.conns[userID]
	return ok
}

// OnlineIDs lists everyone with a live connection.
func (h *Hub) OnlineIDs() []string {
	h.mu.RLock()
	defer h.mu.RUnlock()
	out := make([]string, 0, len(h.conns))
	for id := range h.conns {
		out = append(out, id)
	}
	return out
}

// Kick closes userID's connection, if any (a suspended account). The app
// may try to reconnect; the token check then refuses it.
func (h *Hub) Kick(userID string) {
	h.mu.RLock()
	c := h.conns[userID]
	h.mu.RUnlock()
	if c != nil {
		c.close()
	}
}

func (h *Hub) Online() int {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return len(h.conns)
}

// Send queues msg for userID. Returns false if the user isn't connected or is too slow.
func (h *Hub) Send(userID string, msg any) bool {
	b, err := json.Marshal(msg)
	if err != nil {
		slog.Error("marshal ws message", "err", err)
		return false
	}
	h.mu.RLock()
	c := h.conns[userID]
	h.mu.RUnlock()
	if c == nil {
		return false
	}
	select {
	case c.send <- b:
		return true
	case <-c.done:
		return false
	default:
		slog.Warn("ws send buffer full, dropping connection", "user", userID)
		c.close()
		return false
	}
}

// Broadcast queues msg for every connected user (best effort; slow clients skip it).
func (h *Hub) Broadcast(msg any) {
	b, err := json.Marshal(msg)
	if err != nil {
		return
	}
	h.mu.RLock()
	defer h.mu.RUnlock()
	for _, c := range h.conns {
		select {
		case c.send <- b:
		default:
		}
	}
}
