package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"time"
)

type State struct {
	PersonaID     string                 `json:"persona_id,omitempty"`
	Requested     map[string]bool        `json:"requested"`
	Bots          map[string]string      `json:"bots"`
	LastMessageID map[string]int64       `json:"last_message_id"`
	Greeted       map[string]bool        `json:"greeted"`
	GreetTimes    map[string][]time.Time `json:"greet_times"`
}

type StateStore struct {
	mu   sync.Mutex
	path string
	st   State
}

func LoadState(path string) (*StateStore, error) {
	s := &StateStore{path: path}
	s.st = State{
		Requested:     map[string]bool{},
		Bots:          map[string]string{},
		LastMessageID: map[string]int64{},
		Greeted:       map[string]bool{},
		GreetTimes:    map[string][]time.Time{},
	}
	b, err := os.ReadFile(path)
	if err == nil && len(b) > 0 {
		if err := json.Unmarshal(b, &s.st); err != nil {
			return nil, err
		}
		if s.st.Requested == nil {
			s.st.Requested = map[string]bool{}
		}
		if s.st.Bots == nil {
			s.st.Bots = map[string]string{}
		}
		if s.st.LastMessageID == nil {
			s.st.LastMessageID = map[string]int64{}
		}
		if s.st.Greeted == nil {
			s.st.Greeted = map[string]bool{}
		}
		if s.st.GreetTimes == nil {
			s.st.GreetTimes = map[string][]time.Time{}
		}
	} else if err != nil && !os.IsNotExist(err) {
		return nil, err
	}
	return s, nil
}

func (s *StateStore) saveLocked() error {
	if err := os.MkdirAll(filepath.Dir(s.path), 0o755); err != nil {
		return err
	}
	b, err := json.MarshalIndent(s.st, "", "  ")
	if err != nil {
		return err
	}
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, s.path)
}

func (s *StateStore) PersonaID() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.st.PersonaID
}

func (s *StateStore) SetPersonaID(id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.st.PersonaID = id
	_ = s.saveLocked()
}

func (s *StateStore) Requested(id string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.st.Requested[id]
}

func (s *StateStore) SetRequested(id string, v bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if v {
		s.st.Requested[id] = true
	} else {
		delete(s.st.Requested, id)
	}
	_ = s.saveLocked()
}

func (s *StateStore) Bot(friendID string) string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.st.Bots[friendID]
}

func (s *StateStore) SetBot(friendID, botID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.st.Bots[friendID] = botID
	_ = s.saveLocked()
}

func (s *StateStore) LastMessageID(friendID string) int64 {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.st.LastMessageID[friendID]
}

func (s *StateStore) SetLastMessageID(friendID string, id int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if id > s.st.LastMessageID[friendID] {
		s.st.LastMessageID[friendID] = id
		_ = s.saveLocked()
	}
}

func (s *StateStore) Greeted(friendID string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.st.Greeted[friendID]
}

func (s *StateStore) SetGreeted(friendID string, v bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if v {
		s.st.Greeted[friendID] = true
	} else {
		delete(s.st.Greeted, friendID)
	}
	_ = s.saveLocked()
}

// CanGreet reports whether friendID may be greeted again without exceeding
// maxPerHour greetings in the last hour or maxPerDay in the last 24 hours.
func (s *StateStore) CanGreet(friendID string, maxPerHour, maxPerDay int, now time.Time) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	times := s.pruneGreetTimesLocked(friendID, now)
	hour, day := 0, len(times)
	cutoff := now.Add(-time.Hour)
	for _, t := range times {
		if t.After(cutoff) {
			hour++
		}
	}
	if maxPerHour > 0 && hour >= maxPerHour {
		return false
	}
	if maxPerDay > 0 && day >= maxPerDay {
		return false
	}
	return true
}

func (s *StateStore) RecordGreet(friendID string, now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	times := s.pruneGreetTimesLocked(friendID, now)
	s.st.GreetTimes[friendID] = append(times, now)
	_ = s.saveLocked()
}

func (s *StateStore) pruneGreetTimesLocked(friendID string, now time.Time) []time.Time {
	cutoff := now.Add(-24 * time.Hour)
	old := s.st.GreetTimes[friendID]
	kept := old[:0]
	for _, t := range old {
		if t.After(cutoff) {
			kept = append(kept, t)
		}
	}
	if len(kept) == 0 {
		delete(s.st.GreetTimes, friendID)
		return nil
	}
	s.st.GreetTimes[friendID] = kept
	return kept
}
