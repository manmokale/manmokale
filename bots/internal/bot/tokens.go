package bot

import (
	"encoding/json"
	"os"
	"sync"
)

// TokenStore keeps login tokens on disk (0600) so restarts skip the OTP.
type TokenStore struct {
	path string
	mu   sync.Mutex
	m    map[string]string
}

func OpenTokens(path string) *TokenStore {
	t := &TokenStore{path: path, m: map[string]string{}}
	if b, err := os.ReadFile(path); err == nil {
		_ = json.Unmarshal(b, &t.m)
	}
	return t
}

func (t *TokenStore) Get(id string) string {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.m[id]
}

func (t *TokenStore) Put(id, token string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.m[id] = token
	b, _ := json.MarshalIndent(t.m, "", "  ")
	_ = os.WriteFile(t.path, b, 0o600)
}
