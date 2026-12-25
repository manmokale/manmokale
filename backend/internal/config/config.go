// Package config loads the YAML configuration and applies env overrides.
package config

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"

	"gopkg.in/yaml.v3"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
	"github.com/pavanyewale/manmokale/backend/internal/matching"
	"github.com/pavanyewale/manmokale/backend/internal/rooms"
	"github.com/pavanyewale/manmokale/backend/internal/themes"
	"github.com/pavanyewale/manmokale/backend/internal/topics"
	"github.com/pavanyewale/manmokale/backend/internal/wallet"
)

type Config struct {
	Server struct {
		Addr string `yaml:"addr"`
		Env  string `yaml:"env"`
		// Origins allowed to call the API from a browser (Flutter web). "*" = any.
		CORSOrigins []string `yaml:"cors_origins"`
	} `yaml:"server"`

	Database struct {
		URL      string `yaml:"url"`
		MaxConns int32  `yaml:"max_conns"`
	} `yaml:"database"`

	Auth struct {
		JWTSecret string        `yaml:"jwt_secret"`
		TokenTTL  time.Duration `yaml:"token_ttl"`
		OTP       OTPConfig     `yaml:"otp"`
		// Google: OAuth client IDs (web, iOS, Android) whose ID tokens we
		// accept for "Continue with Google"; none turns it off.
		Google struct {
			ClientIDs []string `yaml:"client_ids"`
		} `yaml:"google"`
	} `yaml:"auth"`

	Users struct {
		MinAge                    int `yaml:"min_age"`
		LocationPrecisionDecimals int `yaml:"location_precision_decimals"`
		// How many public profiles one page of People holds.
		PeoplePageSize int `yaml:"people_page_size"`
		// Recently joined on Home: at most this many, signed up within NewPeopleWithin.
		NewPeopleMax    int           `yaml:"new_people_max"`
		NewPeopleWithin time.Duration `yaml:"new_people_within"`
	} `yaml:"users"`

	Matching matching.Config `yaml:"matching"`

	Calls struct {
		LongCallSeconds int         `yaml:"long_call_seconds"`
		ICEServers      []ICEServer `yaml:"ice_servers"`
	} `yaml:"calls"`

	I18n struct {
		StringsFile     string `yaml:"strings_file"`
		DefaultLanguage string `yaml:"default_language"`
	} `yaml:"i18n"`

	Terms struct {
		File string `yaml:"file"`
	} `yaml:"terms"`

	Billing billing.Config `yaml:"billing"`

	// Wallet: top-ups through a payment gateway and paid gifts in calls.
	Wallet wallet.Config `yaml:"wallet"`

	// Rooms: live audio rooms; the audio goes through LiveKit.
	Rooms   rooms.Config `yaml:"rooms"`
	LiveKit LiveKit      `yaml:"livekit"`

	// Themes: festive looks the app shows between their dates.
	Themes themes.Config `yaml:"themes"`

	// Topics: what people like to talk about, used to suggest people.
	Topics topics.Config `yaml:"topics"`

	// Admin: accounts that are always admins (the first admins); more are
	// made from the admin app. Usually set by env ADMIN_EMAILS, ADMIN_PHONES
	// (comma separated), kept out of the repo.
	Admin struct {
		Emails []string `yaml:"emails"`
		Phones []string `yaml:"phones"`
	} `yaml:"admin"`

	// Storage is an S3-compatible bucket (MinIO) for profile pictures.
	// Empty endpoint = uploads disabled.
	Storage Storage `yaml:"storage"`
}

// LiveKit is the media server for rooms. An empty URL turns rooms off.
type LiveKit struct {
	URL       string `yaml:"url"`     // what the app connects to (ws:// or wss://)
	APIURL    string `yaml:"api_url"` // what the backend calls; empty = from URL
	APIKey    string `yaml:"api_key"`
	APISecret string `yaml:"api_secret"`
}

type Storage struct {
	Endpoint  string `yaml:"endpoint"` // host:port the backend uploads to
	UseSSL    bool   `yaml:"use_ssl"`
	AccessKey string `yaml:"access_key"`
	SecretKey string `yaml:"secret_key"`
	Bucket    string `yaml:"bucket"`
	// PublicURL is where browsers fetch objects: <public_url>/<bucket>/<key>.
	PublicURL string `yaml:"public_url"`
	// MaxAvatarBytes caps an upload (the app resizes before uploading).
	MaxAvatarBytes int64 `yaml:"max_avatar_bytes"`
	// MaxMediaBytes caps a chat video (photos and voice notes are smaller).
	MaxMediaBytes int64 `yaml:"max_media_bytes"`
	// CreateBucket makes the bucket (public read) if missing. Dev only:
	// production credentials are scoped to an existing bucket.
	CreateBucket bool `yaml:"create_bucket"`
}

type OTPConfig struct {
	DevMode     bool          `yaml:"dev_mode"`
	Length      int           `yaml:"length"`
	TTL         time.Duration `yaml:"ttl"`
	Cooldown    time.Duration `yaml:"cooldown"`
	MaxAttempts int           `yaml:"max_attempts"`
}

// ICEServer is sent to clients as-is for WebRTC (STUN/TURN).
type ICEServer struct {
	URLs       []string `yaml:"urls" json:"urls"`
	Username   string   `yaml:"username,omitempty" json:"username,omitempty"`
	Credential string   `yaml:"credential,omitempty" json:"credential,omitempty"`
}

func Load(path string) (*Config, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read config: %w", err)
	}
	var c Config
	if err := yaml.Unmarshal(b, &c); err != nil {
		return nil, fmt.Errorf("parse config: %w", err)
	}
	c.applyEnv()
	if err := c.validate(); err != nil {
		return nil, err
	}
	return &c, nil
}

// splitList reads "a, b,c" as [a b c].
func splitList(v string) []string {
	var out []string
	for _, s := range strings.Split(v, ",") {
		if s = strings.TrimSpace(s); s != "" {
			out = append(out, s)
		}
	}
	return out
}

func (c *Config) applyEnv() {
	if v := os.Getenv("PORT"); v != "" {
		c.Server.Addr = ":" + v
	}
	if v := os.Getenv("APP_ENV"); v != "" {
		c.Server.Env = v
	}
	if v := os.Getenv("CORS_ORIGINS"); v != "" {
		c.Server.CORSOrigins = strings.Split(v, ",")
	}
	if v := os.Getenv("DATABASE_URL"); v != "" {
		c.Database.URL = v
	}
	if v := os.Getenv("JWT_SECRET"); v != "" {
		c.Auth.JWTSecret = v
	}
	if v := os.Getenv("OTP_DEV_MODE"); v != "" {
		c.Auth.OTP.DevMode, _ = strconv.ParseBool(v)
	}
	if v := os.Getenv("BILLING_ENABLED"); v != "" {
		c.Billing.Enabled, _ = strconv.ParseBool(v)
	}
	if v := os.Getenv("WALLET_ENABLED"); v != "" {
		c.Wallet.Enabled, _ = strconv.ParseBool(v)
	}
	if v := os.Getenv("PAYOUT_ADMIN_TOKEN"); v != "" {
		c.Wallet.Payouts.AdminToken = v
	}
	if v := os.Getenv("ADMIN_EMAILS"); v != "" {
		c.Admin.Emails = splitList(v)
	}
	if v := os.Getenv("ADMIN_PHONES"); v != "" {
		c.Admin.Phones = splitList(v)
	}
	if v := os.Getenv("PAYMENT_DUMMY_SECRET"); v != "" {
		c.Wallet.Payments.DummySecret = v
	}
	for env, dst := range map[string]*string{
		"S3_ENDPOINT": &c.Storage.Endpoint, "S3_ACCESS_KEY": &c.Storage.AccessKey,
		"S3_SECRET_KEY": &c.Storage.SecretKey, "S3_BUCKET": &c.Storage.Bucket, "S3_PUBLIC_URL": &c.Storage.PublicURL,
	} {
		if v := os.Getenv(env); v != "" {
			*dst = v
		}
	}
	if v := os.Getenv("S3_CREATE_BUCKET"); v != "" {
		c.Storage.CreateBucket, _ = strconv.ParseBool(v)
	}
	if v := os.Getenv("S3_USE_SSL"); v != "" {
		c.Storage.UseSSL, _ = strconv.ParseBool(v)
	}
	for env, dst := range map[string]*string{
		"LIVEKIT_URL": &c.LiveKit.URL, "LIVEKIT_API_URL": &c.LiveKit.APIURL,
		"LIVEKIT_API_KEY": &c.LiveKit.APIKey, "LIVEKIT_API_SECRET": &c.LiveKit.APISecret,
	} {
		if v := os.Getenv(env); v != "" {
			*dst = v
		}
	}
	if v := os.Getenv("ROOMS_ENABLED"); v != "" {
		c.Rooms.Enabled, _ = strconv.ParseBool(v)
	}
	if v := os.Getenv("TURN_URL"); v != "" {
		c.Calls.ICEServers = append(c.Calls.ICEServers, ICEServer{
			URLs:       []string{v},
			Username:   os.Getenv("TURN_USERNAME"),
			Credential: os.Getenv("TURN_PASSWORD"),
		})
	}
}

func (c *Config) IsProd() bool { return c.Server.Env == "prod" }

func (c *Config) validate() error {
	if err := c.Themes.Validate(); err != nil {
		return err
	}
	if err := c.Topics.Validate(); err != nil {
		return err
	}
	if c.IsProd() {
		if c.Auth.JWTSecret == "" || c.Auth.JWTSecret == "change-me-in-prod" {
			return fmt.Errorf("JWT_SECRET must be set in prod")
		}
		if c.Auth.OTP.DevMode {
			return fmt.Errorf("auth.otp.dev_mode must be false in prod")
		}
	}
	if c.Storage.MaxAvatarBytes <= 0 {
		c.Storage.MaxAvatarBytes = 5 << 20
	}
	if c.Storage.MaxMediaBytes <= 0 {
		c.Storage.MaxMediaBytes = 50 << 20
	}
	c.Storage.PublicURL = strings.TrimRight(c.Storage.PublicURL, "/")
	if c.LiveKit.URL != "" && (c.LiveKit.APIKey == "" || len(c.LiveKit.APISecret) < 32) {
		return fmt.Errorf("livekit: api_key and an api_secret of 32+ characters are required with a url")
	}
	if r := &c.Rooms; true {
		r.MaxSpeakers = max(r.MaxSpeakers, 2)
		r.MaxMembers = max(r.MaxMembers, r.MaxSpeakers)
		if r.HostGrace <= 0 {
			r.HostGrace = time.Minute
		}
		if r.Tick <= 0 {
			r.Tick = 5 * time.Second
		}
	}
	if c.Calls.LongCallSeconds <= 0 {
		c.Calls.LongCallSeconds = 600
	}
	if c.Users.MinAge <= 0 {
		c.Users.MinAge = 18
	}
	if c.Users.PeoplePageSize <= 0 {
		c.Users.PeoplePageSize = 20
	}
	if c.Users.NewPeopleMax <= 0 {
		c.Users.NewPeopleMax = 10
	}
	if c.Users.NewPeopleWithin <= 0 {
		c.Users.NewPeopleWithin = 30 * 24 * time.Hour
	}
	if c.Terms.File == "" {
		c.Terms.File = "config/terms.yaml"
	}
	if c.I18n.DefaultLanguage == "" {
		c.I18n.DefaultLanguage = "en"
	}
	c.Billing.LongCallSeconds = c.Calls.LongCallSeconds
	if err := c.Wallet.Validate(); err != nil {
		return err
	}
	return c.Billing.Validate()
}
