// Package i18n serves the app's languages and UI strings from config/strings.yaml.
// Adding a language or fixing a translation is a config change: no app release.
package i18n

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"os"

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

type Catalog struct {
	Languages []Language                   `yaml:"languages"`
	Strings   map[string]map[string]string `yaml:"strings"`

	def     string
	merged  map[string]map[string]string // each UI language with fallbacks filled in
	version map[string]string            // ETag per language
}

func Load(path, defaultLang string) (*Catalog, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var c Catalog
	if err := yaml.Unmarshal(b, &c); err != nil {
		return nil, fmt.Errorf("parse %s: %w", path, err)
	}
	if _, ok := c.Strings[defaultLang]; !ok {
		return nil, fmt.Errorf("default language %q has no strings", defaultLang)
	}
	c.def = defaultLang
	c.merged = map[string]map[string]string{}
	c.version = map[string]string{}
	for lang := range c.Strings {
		m := map[string]string{}
		for k, v := range c.Strings[defaultLang] {
			m[k] = v
		}
		for k, v := range c.Strings[lang] {
			m[k] = v
		}
		c.merged[lang] = m
		j, _ := json.Marshal(m)
		sum := sha256.Sum256(j)
		c.version[lang] = hex.EncodeToString(sum[:8])
	}
	return &c, nil
}

// IsTalkLanguage reports whether code is a language users can be matched in.
func (c *Catalog) IsTalkLanguage(code string) bool {
	for _, l := range c.Languages {
		if l.Code == code && l.Talk {
			return true
		}
	}
	return false
}

func (c *Catalog) IsUILanguage(code string) bool {
	_, ok := c.merged[code]
	return ok
}

// HandleLanguages: GET /v1/i18n/languages
func (c *Catalog) HandleLanguages(w http.ResponseWriter, r *http.Request) {
	httpx.JSON(w, http.StatusOK, map[string]any{"default": c.def, "languages": c.Languages})
}

// HandleStrings: GET /v1/i18n/strings/{lang}. Unknown languages get the default.
// Supports If-None-Match so the app can cache strings.
func (c *Catalog) HandleStrings(w http.ResponseWriter, r *http.Request) {
	lang := chi.URLParam(r, "lang")
	if !c.IsUILanguage(lang) {
		lang = c.def
	}
	etag := `"` + c.version[lang] + `"`
	w.Header().Set("ETag", etag)
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"lang": lang, "version": c.version[lang], "strings": c.merged[lang]})
}
