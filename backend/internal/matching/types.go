// Package matching pairs waiting users by gender preference, language and distance.
//
// The queue is in memory: this is a single-process monolith, and a waiting
// ticket is meaningless after a restart (clients just re-request). If the app
// later runs on several instances, put an implementation of the same Engine
// API in front of Redis; nothing outside this package needs to change.
package matching

import (
	"time"
)

type Gender string

const (
	Male   Gender = "male"
	Female Gender = "female"
	Other  Gender = "other"
	Any    Gender = "any" // only valid as a preference
)

func (g Gender) Valid() bool { return g == Male || g == Female || g == Other }

func (g Gender) ValidWant() bool { return g == Male || g == Female || g == Any }

type RadiusStep struct {
	After time.Duration `yaml:"after"`
	Km    float64       `yaml:"km"` // 0 = anywhere
}

type Config struct {
	TickInterval     time.Duration `yaml:"tick_interval"`
	MaxWait          time.Duration `yaml:"max_wait"`
	RecentPeerWindow int           `yaml:"recent_peer_window"`
	// After both have waited this long with nobody else around, recent
	// partners may be matched again (a fresh person still wins). 0 = never.
	RecentPeerGrace time.Duration `yaml:"recent_peer_grace"`
	RadiusSteps     []RadiusStep  `yaml:"radius_steps"`
}

// Ticket is one user waiting for a match. Everything except Want, Languages and
// MaxDistanceKm comes from the server's own copy of the profile.
type Ticket struct {
	UserID    string
	Gender    Gender
	Want      Gender
	Languages []string // languages chosen for this session; [0] = preferred
	// Coarse location; nil if the user did not share it.
	Lat, Lng *float64
	// The user's own cap. 0 = anywhere.
	MaxDistanceKm float64
	// Users this one has blocked or been blocked by.
	Blocked map[string]struct{}
	// People ready to receive calls already offered in this search (declined,
	// missed or skipped): not offered again. Only touched while the ticket
	// is out of the queue (Take ... Requeue).
	Skip map[string]struct{}

	EnqueuedAt time.Time
}

type Match struct {
	A, B            *Ticket
	CommonLanguages []string // ordered by A's preference
	// Set for a paid direct call: Payer (one of A, B) pays Rate per minute
	// to the other. The stranger queue never sets them.
	Rate  int64
	Payer string
	// A video call (direct calls only).
	Video bool
	// A direct call (friend or public profile), not the stranger queue: it
	// can be switched to video.
	Direct bool
}
