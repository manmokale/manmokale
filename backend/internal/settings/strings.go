package settings

import (
	"context"
	"fmt"
	"log/slog"
	"net/http"
	"sort"
	"strings"
	"sync"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/i18n"
)

// Strings keeps the app's UI strings in the database (one row per language
// and key; strings.yaml holds the defaults, as for settings) and serves
// them through the catalog.
type Strings struct {
	Pool    *pgxpool.Pool
	Catalog *i18n.Catalog
	// Languages are the current languages (an admin-edited setting).
	Languages func() []i18n.Language

	mu  sync.Mutex
	cur map[string]map[string]string // lang -> key -> value
}

// Load seeds every string from the file and serves what is stored.
func (s *Strings) Load(ctx context.Context, file map[string]map[string]string) error {
	var langs, keys, values []string
	for lang, m := range file {
		for k, v := range m {
			langs, keys, values = append(langs, lang), append(keys, k), append(values, v)
		}
	}
	if _, err := s.Pool.Exec(ctx, `
		INSERT INTO ui_strings (lang, key, value, file_value)
		SELECT l, k, v, v FROM unnest($1::text[], $2::text[], $3::text[]) AS t(l, k, v)
		ON CONFLICT (lang, key) DO UPDATE SET
		    value = CASE WHEN ui_strings.value = ui_strings.file_value THEN EXCLUDED.file_value ELSE ui_strings.value END,
		    file_value = EXCLUDED.file_value
		WHERE ui_strings.file_value <> EXCLUDED.file_value`, langs, keys, values); err != nil {
		return fmt.Errorf("seed strings: %w", err)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.reload(ctx)
}

// reload reads every string and serves them. Call with mu held.
func (s *Strings) reload(ctx context.Context) error {
	rows, err := s.Pool.Query(ctx, `SELECT lang, key, value FROM ui_strings`)
	if err != nil {
		return err
	}
	defer rows.Close()
	cur := map[string]map[string]string{}
	for rows.Next() {
		var l, k, v string
		if err := rows.Scan(&l, &k, &v); err != nil {
			return err
		}
		if cur[l] == nil {
			cur[l] = map[string]string{}
		}
		cur[l][k] = v
	}
	if err := rows.Err(); err != nil {
		return err
	}
	s.cur = cur
	return s.serve()
}

// serve puts the current strings and languages in the catalog. Call with
// mu held.
func (s *Strings) serve() error {
	// Only UI languages are served; others have no strings to show.
	strs := map[string]map[string]string{}
	for _, l := range s.Languages() {
		if m, ok := s.cur[l.Code]; ok && l.UI {
			strs[l.Code] = m
		}
	}
	if def := s.Catalog.Default(); strs[def] == nil {
		strs[def] = s.cur[def]
	}
	return s.Catalog.Replace(s.Languages(), strs)
}

// Rebuild serves the strings again, after the languages changed.
func (s *Strings) Rebuild() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.cur == nil {
		return // not loaded yet
	}
	if err := s.serve(); err != nil {
		slog.Error("rebuild strings", "err", err)
	}
}

func (s *Strings) uiLanguages() []string {
	def := s.Catalog.Default()
	out := []string{def}
	for _, l := range s.Languages() {
		if l.UI && l.Code != def {
			out = append(out, l.Code)
		}
	}
	return out
}

// HandleList: GET /v1/admin/strings — every key with its text and default
// per UI language.
func (s *Strings) HandleList(w http.ResponseWriter, r *http.Request) {
	rows, err := s.Pool.Query(r.Context(), `SELECT lang, key, value, file_value FROM ui_strings`)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	defer rows.Close()
	type entry struct {
		Key      string            `json:"key"`
		Values   map[string]string `json:"values"`
		Defaults map[string]string `json:"defaults"`
		Changed  bool              `json:"changed"`
	}
	by := map[string]*entry{}
	for rows.Next() {
		var l, k, v, f string
		if err := rows.Scan(&l, &k, &v, &f); err != nil {
			httpx.Internal(w, r, err)
			return
		}
		e := by[k]
		if e == nil {
			e = &entry{Key: k, Values: map[string]string{}, Defaults: map[string]string{}}
			by[k] = e
		}
		e.Values[l], e.Defaults[l] = v, f
		if v != f {
			e.Changed = true
		}
	}
	if err := rows.Err(); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	list := make([]*entry, 0, len(by))
	for _, e := range by {
		list = append(list, e)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].Key < list[j].Key })
	httpx.JSON(w, http.StatusOK, map[string]any{"languages": s.uiLanguages(), "strings": list})
}

// HandlePut: PUT /v1/admin/strings/{key} {"values": {"en": "...", "hi": "..."}}.
// An empty text (other than the default language's) falls back to the
// default language.
func (s *Strings) HandlePut(w http.ResponseWriter, r *http.Request) {
	key := chi.URLParam(r, "key")
	var req struct {
		Values map[string]string `json:"values"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	def := s.Catalog.Default()
	if _, ok := s.cur[def][key]; !ok {
		httpx.Error(w, http.StatusNotFound, "not_found", "no such string")
		return
	}
	ui := map[string]bool{}
	for _, l := range s.uiLanguages() {
		ui[l] = true
	}
	for l, v := range req.Values {
		if !ui[l] {
			httpx.Error(w, http.StatusBadRequest, "invalid_setting", "not an app language: "+l)
			return
		}
		if l == def && strings.TrimSpace(v) == "" {
			httpx.Error(w, http.StatusBadRequest, "invalid_setting", "the "+def+" text can't be empty")
			return
		}
	}
	tx, err := s.Pool.Begin(r.Context())
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	defer tx.Rollback(r.Context())
	by := nullID(httpx.UserID(r.Context()))
	for l, v := range req.Values {
		if _, err := tx.Exec(r.Context(), `
			INSERT INTO ui_strings (lang, key, value, updated_by) VALUES ($1, $2, $3, $4)
			ON CONFLICT (lang, key) DO UPDATE SET value = EXCLUDED.value, updated_at = now(), updated_by = EXCLUDED.updated_by`,
			l, key, v, by); err != nil {
			httpx.Internal(w, r, err)
			return
		}
	}
	if err := tx.Commit(r.Context()); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	if err := s.reload(r.Context()); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	slog.Info("string saved", "key", key, "by", by)
	httpx.JSON(w, http.StatusOK, map[string]any{"ok": true})
}

// HandleReset: POST /v1/admin/strings/{key}/reset — back to strings.yaml.
func (s *Strings) HandleReset(w http.ResponseWriter, r *http.Request) {
	key := chi.URLParam(r, "key")
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, err := s.Pool.Exec(r.Context(),
		`UPDATE ui_strings SET value = file_value, updated_at = now(), updated_by = $2 WHERE key = $1`,
		key, nullID(httpx.UserID(r.Context()))); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	if err := s.reload(r.Context()); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"ok": true})
}
