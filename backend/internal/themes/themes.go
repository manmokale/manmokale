// Package themes holds festive looks (Christmas, Diwali, ...) that switch on
// by date from config, so the app changes for a season without a release.
package themes

import (
	"fmt"
	"net/http"
	"regexp"
	"time"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

// Effects the app knows how to draw; a new one needs an app release.
var effects = map[string]bool{"": true, "snow": true}

var hexColor = regexp.MustCompile(`^#[0-9A-Fa-f]{6}$`)

// Theme is one festive look, live from From until To.
type Theme struct {
	Name string    `yaml:"name" json:"name"`
	From time.Time `yaml:"from" json:"from"`
	To   time.Time `yaml:"to" json:"to"`
	// Greeting is a strings.yaml key shown in a banner on Home.
	Greeting string `yaml:"greeting" json:"greeting"`
	// Emoji goes in front of the greeting.
	Emoji string `yaml:"emoji" json:"emoji"`
	// Effect is drawn over Home: "snow", or empty for none.
	Effect string `yaml:"effect" json:"effect"`
	// Background: three colors for the soft page gradient.
	Background []string `yaml:"background" json:"background"`
	// Blobs: three colors for the drifting glows behind the page.
	Blobs []string `yaml:"blobs" json:"blobs"`
}

type Config struct {
	List []Theme `yaml:"list"`
}

// Validate checks the dates and colors, so a typo fails at startup.
func (c Config) Validate() error {
	for _, t := range c.List {
		if t.Name == "" {
			return fmt.Errorf("themes: a theme has no name")
		}
		if !t.To.After(t.From) {
			return fmt.Errorf("themes: %s ends before it starts", t.Name)
		}
		if !effects[t.Effect] {
			return fmt.Errorf("themes: %s has unknown effect %q", t.Name, t.Effect)
		}
		for _, cs := range [][]string{t.Background, t.Blobs} {
			if len(cs) != 0 && len(cs) != 3 {
				return fmt.Errorf("themes: %s needs 3 colors per list", t.Name)
			}
			for _, h := range cs {
				if !hexColor.MatchString(h) {
					return fmt.Errorf("themes: %s has bad color %q", t.Name, h)
				}
			}
		}
	}
	return nil
}

// Active is the theme live at now, the first one listed if several are.
func (c Config) Active(now time.Time) *Theme {
	for i, t := range c.List {
		if !now.Before(t.From) && now.Before(t.To) {
			return &c.List[i]
		}
	}
	return nil
}

// Handle: GET /v1/theme. {"theme": null} when nothing festive is on.
func (c Config) Handle(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "public, max-age=300")
	httpx.JSON(w, http.StatusOK, map[string]any{"theme": c.Active(time.Now())})
}
