// Package terms serves the terms and conditions from config/terms.yaml.
// Changing the text is a config change. Raising `version` asks everyone to
// accept again: the app shows the terms until they do.
package terms

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"strings"
	"sync/atomic"

	"gopkg.in/yaml.v3"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

type Section struct {
	Heading string `yaml:"heading" json:"heading"`
	Body    string `yaml:"body" json:"body"`
}

// Doc is the terms in one language.
type Doc struct {
	Title    string    `yaml:"title" json:"title"`
	Intro    string    `yaml:"intro" json:"intro"`
	Sections []Section `yaml:"sections" json:"sections"`
}

type Terms struct {
	Version   int            `yaml:"version"`
	Updated   string         `yaml:"updated"`
	Default   string         `yaml:"default_language"`
	Languages map[string]Doc `yaml:"languages"`

	etag map[string]string
}

// Load reads the terms and fills in {placeholders} from vars (the platform's
// cut, the minimum age...), so the text always matches the config.
func Load(path string, vars map[string]string) (*Terms, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	t, err := Parse(b, vars)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	return t, nil
}

// Parse reads terms YAML (as in terms.yaml) and fills in vars.
func Parse(b []byte, vars map[string]string) (*Terms, error) {
	var t Terms
	if err := yaml.Unmarshal(b, &t); err != nil {
		return nil, fmt.Errorf("parse: %w", err)
	}
	if t.Version <= 0 {
		return nil, fmt.Errorf("version must be 1 or more")
	}
	if t.Default == "" {
		t.Default = "en"
	}
	if _, ok := t.Languages[t.Default]; !ok {
		return nil, fmt.Errorf("no terms in the default language %q", t.Default)
	}
	pairs := []string{}
	for k, v := range vars {
		pairs = append(pairs, "{"+k+"}", v)
	}
	r := strings.NewReplacer(pairs...)
	fill := func(s string) string { return reflow(r.Replace(s)) }
	t.etag = map[string]string{}
	for lang, d := range t.Languages {
		d.Title, d.Intro = fill(d.Title), fill(strings.TrimSpace(d.Intro))
		for i := range d.Sections {
			d.Sections[i].Heading = fill(d.Sections[i].Heading)
			d.Sections[i].Body = fill(strings.TrimSpace(d.Sections[i].Body))
		}
		t.Languages[lang] = d
		j, _ := json.Marshal(struct {
			V   int
			U   string
			Doc Doc
		}{t.Version, t.Updated, d})
		sum := sha256.Sum256(j)
		t.etag[lang] = `"` + hex.EncodeToString(sum[:8]) + `"`
	}
	return &t, nil
}

// reflow joins the lines of each paragraph (the file wraps them to read
// well there), keeping blank lines between paragraphs and each "•" item on
// its own line, so the app wraps the text to the screen.
func reflow(s string) string {
	paras := strings.Split(strings.TrimSpace(s), "\n\n")
	for i, p := range paras {
		var b strings.Builder
		for _, line := range strings.Split(p, "\n") {
			line = strings.TrimSpace(line)
			switch {
			case line == "":
			case b.Len() == 0:
				b.WriteString(line)
			case strings.HasPrefix(line, "•"):
				b.WriteString("\n" + line)
			default:
				b.WriteString(" " + line)
			}
		}
		paras[i] = b.String()
	}
	return strings.Join(paras, "\n\n")
}

// Handle: GET /v1/terms?lang=hi. A language without its own text gets the
// default one. Public: shown before login.
func (t *Terms) Handle(w http.ResponseWriter, r *http.Request) {
	lang := r.URL.Query().Get("lang")
	if _, ok := t.Languages[lang]; !ok {
		lang = t.Default
	}
	w.Header().Set("ETag", t.etag[lang])
	if r.Header.Get("If-None-Match") == t.etag[lang] {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	d := t.Languages[lang]
	httpx.JSON(w, http.StatusOK, map[string]any{
		"version": t.Version, "updated": t.Updated, "lang": lang,
		"title": d.Title, "intro": d.Intro, "sections": d.Sections,
	})
}

// Live is the terms being served; admins replace them while the server runs.
type Live struct{ p atomic.Pointer[Terms] }

// Set serves t from now on.
func (l *Live) Set(t *Terms) { l.p.Store(t) }

// Get is the terms being served.
func (l *Live) Get() *Terms { return l.p.Load() }

// Version is the current terms version.
func (l *Live) Version() int { return l.p.Load().Version }

// Handle: GET /v1/terms.
func (l *Live) Handle(w http.ResponseWriter, r *http.Request) { l.p.Load().Handle(w, r) }
