// Package settings keeps the settings admins edit (sections of config.yaml,
// the terms, the languages) in the database, and puts saved changes live.
//
// The YAML files hold the defaults. Each row remembers the file text it last
// saw (file_value): at start, a row nobody changed follows the file, so a
// default changed in the repo still reaches production; a row an admin
// changed keeps the admin's value until they reset it.
package settings

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"gopkg.in/yaml.v3"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

// Section is one group of settings, edited as YAML text.
type Section struct {
	Key   string
	Title string
	About string
	// Note: anything the admin should know (e.g. what applies only after
	// a restart).
	Note string
	// Default is the file's text for this section.
	Default []byte
	// Locked lists fields an env var sets in this deployment; the env wins.
	Locked []string
	// Check parses and validates text; apply puts it live.
	Check func(text []byte) (apply func(), err error)
}

// Store holds the sections.
type Store struct {
	Pool *pgxpool.Pool

	mu   sync.Mutex // one save at a time
	list []*Section
	by   map[string]*Section
}

// Add registers a section. Sections load in the order they are added.
func (s *Store) Add(sec *Section) {
	if s.by == nil {
		s.by = map[string]*Section{}
	}
	s.list = append(s.list, sec)
	s.by[sec.Key] = sec
}

// Section is the registered section with this key, or nil.
func (s *Store) Section(key string) *Section { return s.by[key] }

// seedSQL inserts a missing row, and moves a row nobody changed to the
// file's new text.
const seedSQL = `
INSERT INTO settings (key, value, file_value) VALUES ($1, $2, $2)
ON CONFLICT (key) DO UPDATE SET
    value = CASE WHEN settings.value = settings.file_value THEN EXCLUDED.file_value ELSE settings.value END,
    file_value = EXCLUDED.file_value
WHERE settings.file_value <> EXCLUDED.file_value
RETURNING value`

// Load seeds every section from its file default and puts the stored
// value live. A stored value that no longer passes its checks is logged
// and the file default is used instead, so a bad row cannot stop the
// server.
func (s *Store) Load(ctx context.Context) error {
	for _, sec := range s.list {
		if _, err := s.Pool.Exec(ctx, seedSQL, sec.Key, string(sec.Default)); err != nil {
			return fmt.Errorf("seed setting %s: %w", sec.Key, err)
		}
		var value string
		if err := s.Pool.QueryRow(ctx, `SELECT value FROM settings WHERE key = $1`, sec.Key).Scan(&value); err != nil {
			return fmt.Errorf("read setting %s: %w", sec.Key, err)
		}
		apply, err := sec.Check([]byte(value))
		if err != nil {
			slog.Error("stored setting is invalid: using the file default", "key", sec.Key, "err", err)
			if apply, err = sec.Check(sec.Default); err != nil {
				return fmt.Errorf("setting %s: file default: %w", sec.Key, err)
			}
		}
		apply()
	}
	return nil
}

// ErrInvalid wraps a value that did not pass its section's checks.
type ErrInvalid struct{ Err error }

func (e ErrInvalid) Error() string { return e.Err.Error() }

var errUnknown = errors.New("unknown setting")

// Save checks text, stores it and puts it live.
func (s *Store) Save(ctx context.Context, key, text, by string) error {
	sec := s.by[key]
	if sec == nil {
		return errUnknown
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	apply, err := sec.Check([]byte(text))
	if err != nil {
		return ErrInvalid{err}
	}
	if _, err := s.Pool.Exec(ctx,
		`UPDATE settings SET value = $2, updated_at = now(), updated_by = $3 WHERE key = $1`,
		key, text, nullID(by)); err != nil {
		return err
	}
	apply()
	slog.Info("setting saved", "key", key, "by", by)
	return nil
}

// Reset goes back to the file default.
func (s *Store) Reset(ctx context.Context, key, by string) error {
	sec := s.by[key]
	if sec == nil {
		return errUnknown
	}
	return s.Save(ctx, key, string(sec.Default), by)
}

func nullID(id string) any {
	if id == "" {
		return nil
	}
	return id
}

// ---------------------------------------------------------------- admin API

// HandleList: GET /v1/admin/settings.
func (s *Store) HandleList(w http.ResponseWriter, r *http.Request) {
	rows, err := s.Pool.Query(r.Context(), `
		SELECT s.key, s.value <> s.file_value, s.updated_at, COALESCE(u.display_name, '')
		FROM settings s LEFT JOIN users u ON u.id = s.updated_by`)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	type meta struct {
		changed bool
		at      time.Time
		by      string
	}
	got := map[string]meta{}
	for rows.Next() {
		var k string
		var m meta
		if err := rows.Scan(&k, &m.changed, &m.at, &m.by); err != nil {
			rows.Close()
			httpx.Internal(w, r, err)
			return
		}
		got[k] = m
	}
	rows.Close()
	out := []map[string]any{}
	for _, sec := range s.list {
		m := got[sec.Key]
		out = append(out, map[string]any{
			"key": sec.Key, "title": sec.Title, "about": sec.About,
			"changed": m.changed, "updated_at": m.at, "updated_by": m.by,
		})
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"sections": out})
}

// HandleGet: GET /v1/admin/settings/{key}.
func (s *Store) HandleGet(w http.ResponseWriter, r *http.Request) {
	sec := s.by[chi.URLParam(r, "key")]
	if sec == nil {
		httpx.Error(w, http.StatusNotFound, "not_found", "no such setting")
		return
	}
	var value string
	err := s.Pool.QueryRow(r.Context(), `SELECT value FROM settings WHERE key = $1`, sec.Key).Scan(&value)
	if errors.Is(err, pgx.ErrNoRows) {
		value = string(sec.Default)
	} else if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	locked := sec.Locked
	if locked == nil {
		locked = []string{}
	}
	httpx.JSON(w, http.StatusOK, map[string]any{
		"key": sec.Key, "title": sec.Title, "about": sec.About, "note": sec.Note,
		"value": value, "default": string(sec.Default), "locked": locked,
	})
}

// HandlePut: PUT /v1/admin/settings/{key} {"value": "<yaml>"}.
func (s *Store) HandlePut(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Value string `json:"value"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	s.reply(w, r, s.Save(r.Context(), chi.URLParam(r, "key"), req.Value, httpx.UserID(r.Context())))
}

// HandleReset: POST /v1/admin/settings/{key}/reset.
func (s *Store) HandleReset(w http.ResponseWriter, r *http.Request) {
	s.reply(w, r, s.Reset(r.Context(), chi.URLParam(r, "key"), httpx.UserID(r.Context())))
}

func (s *Store) reply(w http.ResponseWriter, r *http.Request, err error) {
	var bad ErrInvalid
	switch {
	case err == nil:
		httpx.JSON(w, http.StatusOK, map[string]any{"ok": true})
	case errors.Is(err, errUnknown):
		httpx.Error(w, http.StatusNotFound, "not_found", "no such setting")
	case errors.As(err, &bad):
		httpx.Error(w, http.StatusBadRequest, "invalid_setting", bad.Error())
	default:
		httpx.Internal(w, r, err)
	}
}

// ---------------------------------------------------------------- YAML

// Decode reads text into v strictly: an unknown field (a typo) is an
// error. Fields the text leaves out keep what v already holds.
func Decode(text []byte, v any) error {
	d := yaml.NewDecoder(bytes.NewReader(text))
	d.KnownFields(true)
	if err := d.Decode(v); err != nil && !errors.Is(err, io.EOF) {
		return err
	}
	return nil
}

// Extract is the text of one section of a YAML file, comments kept: the
// value at path (e.g. "auth", "otp"), without the keys in drop (dotted,
// relative to it). With only, just those top keys are kept.
func Extract(file []byte, path []string, drop []string, only []string) ([]byte, error) {
	var doc yaml.Node
	if err := yaml.Unmarshal(file, &doc); err != nil {
		return nil, err
	}
	n := &doc
	if n.Kind == yaml.DocumentNode && len(n.Content) == 1 {
		n = n.Content[0]
	}
	var head string
	for _, k := range path {
		var key *yaml.Node
		key, n = lookup(n, k)
		if n == nil {
			return nil, fmt.Errorf("no %q in the file", k)
		}
		head = key.HeadComment
	}
	n = clone(n)
	if n.HeadComment == "" {
		n.HeadComment = head
	}
	for _, d := range drop {
		remove(n, splitDots(d))
	}
	if len(only) > 0 {
		n.HeadComment = "" // about the whole block, not the few keys kept
	}
	if len(only) > 0 && n.Kind == yaml.MappingNode {
		keep := map[string]bool{}
		for _, k := range only {
			keep[k] = true
		}
		var c []*yaml.Node
		for i := 0; i+1 < len(n.Content); i += 2 {
			if keep[n.Content[i].Value] {
				c = append(c, n.Content[i], n.Content[i+1])
			}
		}
		n.Content = c
	}
	var buf bytes.Buffer
	e := yaml.NewEncoder(&buf)
	e.SetIndent(2)
	if err := e.Encode(n); err != nil {
		return nil, err
	}
	_ = e.Close()
	return unescape(buf.Bytes()), nil
}

// unescape turns the encoder's \UXXXXXXXX escapes (it writes emoji that
// way) back into the characters, so admins see 🌹, not \U0001F339. Both
// are the same YAML.
func unescape(b []byte) []byte {
	var out []byte
	for i := 0; i < len(b); i++ {
		if b[i] == '\\' && i+10 <= len(b) && b[i+1] == 'U' {
			if r, err := strconv.ParseUint(string(b[i+2:i+10]), 16, 32); err == nil {
				out = utf8.AppendRune(out, rune(r))
				i += 9
				continue
			}
		}
		if b[i] == '\\' && i+1 < len(b) {
			out = append(out, b[i], b[i+1]) // keep other escapes (and \\) whole
			i++
			continue
		}
		out = append(out, b[i])
	}
	return out
}

func lookup(m *yaml.Node, k string) (key, val *yaml.Node) {
	if m == nil || m.Kind != yaml.MappingNode {
		return nil, nil
	}
	for i := 0; i+1 < len(m.Content); i += 2 {
		if m.Content[i].Value == k {
			return m.Content[i], m.Content[i+1]
		}
	}
	return nil, nil
}

func remove(m *yaml.Node, path []string) {
	if m == nil || m.Kind != yaml.MappingNode || len(path) == 0 {
		return
	}
	for i := 0; i+1 < len(m.Content); i += 2 {
		if m.Content[i].Value != path[0] {
			continue
		}
		if len(path) == 1 {
			m.Content = append(m.Content[:i], m.Content[i+2:]...)
		} else {
			remove(m.Content[i+1], path[1:])
		}
		return
	}
}

func clone(n *yaml.Node) *yaml.Node {
	c := *n
	c.Content = make([]*yaml.Node, len(n.Content))
	for i, ch := range n.Content {
		c.Content[i] = clone(ch)
	}
	return &c
}

func splitDots(s string) []string {
	var out []string
	start := 0
	for i := 0; i < len(s); i++ {
		if s[i] == '.' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	return append(out, s[start:])
}
