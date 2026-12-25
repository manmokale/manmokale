// Package appcfg holds small setting sections that several packages read
// live (admins change them from the admin app).
package appcfg

import "time"

// Users: profile rules and how People pages are sized.
type Users struct {
	MinAge                    int `yaml:"min_age"`
	LocationPrecisionDecimals int `yaml:"location_precision_decimals"`
	// How many public profiles one page of People holds.
	PeoplePageSize int `yaml:"people_page_size"`
	// Recently joined on Home: at most this many, signed up within NewPeopleWithin.
	NewPeopleMax    int           `yaml:"new_people_max"`
	NewPeopleWithin time.Duration `yaml:"new_people_within"`
}

// Normalize fills in defaults.
func (u *Users) Normalize() {
	if u.MinAge <= 0 {
		u.MinAge = 18
	}
	if u.PeoplePageSize <= 0 {
		u.PeoplePageSize = 20
	}
	if u.NewPeopleMax <= 0 {
		u.NewPeopleMax = 10
	}
	if u.NewPeopleWithin <= 0 {
		u.NewPeopleWithin = 30 * 24 * time.Hour
	}
}

// Uploads: size limits for photos and videos.
type Uploads struct {
	// MaxAvatarBytes caps a photo upload (the app resizes before uploading).
	MaxAvatarBytes int64 `yaml:"max_avatar_bytes"`
	// MaxMediaBytes caps a chat video (photos and voice notes are smaller).
	MaxMediaBytes int64 `yaml:"max_media_bytes"`
}

// Normalize fills in defaults.
func (u *Uploads) Normalize() {
	if u.MaxAvatarBytes <= 0 {
		u.MaxAvatarBytes = 5 << 20
	}
	if u.MaxMediaBytes <= 0 {
		u.MaxMediaBytes = 50 << 20
	}
}
