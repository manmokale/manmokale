package auth

import (
	"crypto/rand"
	"crypto/subtle"
	"errors"
	"fmt"
	"log/slog"
	"math/big"
	"sync"
	"time"
)

var (
	ErrOTPCooldown = errors.New("otp_cooldown")
	ErrOTPInvalid  = errors.New("otp_invalid")
)

// SMSSender delivers OTPs. Plug in MSG91 / Twilio / Firebase etc. here.
type SMSSender interface {
	SendOTP(phone, code string) error
}

// LogSender only logs the code. For development.
type LogSender struct{}

func (LogSender) SendOTP(phone, code string) error {
	slog.Info("DEV OTP", "phone", phone, "code", code)
	return nil
}

type otpEntry struct {
	code     string
	expires  time.Time
	sentAt   time.Time
	attempts int
}

// OTPStore keeps pending codes in memory (fine for a single instance; codes live minutes).
type OTPStore struct {
	Length      int
	TTL         time.Duration
	Cooldown    time.Duration
	MaxAttempts int
	Sender      SMSSender

	mu      sync.Mutex
	pending map[string]*otpEntry
}

// SetLimits changes the code length and limits (admins edit them live).
func (s *OTPStore) SetLimits(length int, ttl, cooldown time.Duration, maxAttempts int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.Length, s.TTL, s.Cooldown, s.MaxAttempts = length, ttl, cooldown, maxAttempts
}

func (s *OTPStore) Request(phone string) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.pending == nil {
		s.pending = map[string]*otpEntry{}
	}
	now := time.Now()
	if e, ok := s.pending[phone]; ok && now.Sub(e.sentAt) < s.Cooldown {
		return "", ErrOTPCooldown
	}
	code, err := randomDigits(s.Length)
	if err != nil {
		return "", err
	}
	if err := s.Sender.SendOTP(phone, code); err != nil {
		return "", fmt.Errorf("send otp: %w", err)
	}
	s.pending[phone] = &otpEntry{code: code, expires: now.Add(s.TTL), sentAt: now}
	// opportunistic cleanup
	for p, e := range s.pending {
		if now.After(e.expires) {
			delete(s.pending, p)
		}
	}
	return code, nil
}

func (s *OTPStore) Verify(phone, code string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	e, ok := s.pending[phone]
	if !ok || time.Now().After(e.expires) {
		return ErrOTPInvalid
	}
	e.attempts++
	if e.attempts > s.MaxAttempts {
		delete(s.pending, phone)
		return ErrOTPInvalid
	}
	if subtle.ConstantTimeCompare([]byte(e.code), []byte(code)) != 1 {
		return ErrOTPInvalid
	}
	delete(s.pending, phone)
	return nil
}

func randomDigits(n int) (string, error) {
	if n <= 0 {
		n = 6
	}
	b := make([]byte, n)
	for i := range b {
		d, err := rand.Int(rand.Reader, big.NewInt(10))
		if err != nil {
			return "", err
		}
		b[i] = byte('0' + d.Int64())
	}
	return string(b), nil
}
