// Package i18n serves the app's languages and UI strings. config/strings.yaml
// holds the defaults; the database holds what the app is served (admins edit
// it), and a changed string reaches the app without a release.
package i18n

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"sync/atomic"

	"github.com/go-chi/chi/v5"
	"gopkg.in/yaml.v3"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

type Language struct {
	Code   string `yaml:"code" json:"code"`
	Name   string `yaml:"name" json:"name"`
	Native string `yaml:"native" json:"native"`
	UI     bool   `yaml:"ui" json:"ui"`
	Talk   bool   `yaml:"talk" json:"talk"`
}

// File is strings.yaml: the languages and, per language, key → text.
type File struct {
	Languages []Language                   `yaml:"languages"`
	Strings   map[string]map[string]string `yaml:"strings"`
}

// ReadFile reads strings.yaml.
func ReadFile(path string) (*File, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var f File
	if err := yaml.Unmarshal(b, &f); err != nil {
		return nil, fmt.Errorf("parse %s: %w", path, err)
	}
	return &f, nil
}

// Catalog is what the app is served. Replace swaps it whole, so readers
// never see half an update.
type Catalog struct {
	def string
	cur atomic.Pointer[data]
}

type data struct {
	languages []Language
	merged    map[string]map[string]string // each UI language with fallbacks filled in
	version   map[string]string            // ETag per language
}

// New makes a catalog from languages and strings.
func New(defaultLang string, langs []Language, strs map[string]map[string]string) (*Catalog, error) {
	c := &Catalog{def: defaultLang}
	return c, c.Replace(langs, strs)
}

// Default is the fallback language.
func (c *Catalog) Default() string { return c.def }

// Replace serves new languages and strings from now on.
func (c *Catalog) Replace(langs []Language, strs map[string]map[string]string) error {
	if _, ok := strs[c.def]; !ok {
		return fmt.Errorf("default language %q has no strings", c.def)
	}
	d := &data{languages: langs, merged: map[string]map[string]string{}, version: map[string]string{}}
	for lang := range strs {
		m := map[string]string{}
		for k, v := range strs[c.def] {
			m[k] = v
		}
		for k, v := range strs[lang] {
			if v != "" {
				m[k] = v
			}
		}
		d.merged[lang] = m
		j, _ := json.Marshal(m)
		sum := sha256.Sum256(j)
		d.version[lang] = hex.EncodeToString(sum[:8])
	}
	c.cur.Store(d)
	return nil
}

// Languages are the known languages.
func (c *Catalog) Languages() []Language { return c.cur.Load().languages }

// IsTalkLanguage: can users pick code as a language to talk in?
func (c *Catalog) IsTalkLanguage(code string) bool {
	for _, l := range c.cur.Load().languages {
		if l.Code == code && l.Talk {
			return true
		}
	}
	return false
}

// IsUILanguage: can the app be shown in code?
func (c *Catalog) IsUILanguage(code string) bool {
	_, ok := c.cur.Load().merged[code]
	return ok
}

// HandleLanguages: GET /v1/i18n/languages.
func (c *Catalog) HandleLanguages(w http.ResponseWriter, r *http.Request) {
	httpx.JSON(w, http.StatusOK, map[string]any{"default": c.def, "languages": c.cur.Load().languages})
}

// HandleStrings: GET /v1/i18n/strings/{lang}, with an ETag.
func (c *Catalog) HandleStrings(w http.ResponseWriter, r *http.Request) {
	d := c.cur.Load()
	lang := chi.URLParam(r, "lang")
	if _, ok := d.merged[lang]; !ok {
		lang = c.def
	}
	etag := `"` + d.version[lang] + `"`
	w.Header().Set("ETag", etag)
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"lang": lang, "version": d.version[lang], "strings": d.merged[lang]})
}
