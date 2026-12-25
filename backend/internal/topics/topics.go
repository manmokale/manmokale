// Package topics is the list of things people like to talk about. The list
// and how many one person may pick come from config; a topic's name is the
// strings key topic_<id>.
package topics

import (
	"errors"
	"fmt"
	"net/http"
	"regexp"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

// ErrInvalid: an unknown topic, or more than Max.
var ErrInvalid = errors.New("invalid_topics")

var idPattern = regexp.MustCompile(`^[a-z0-9_]{1,32}$`)

type Topic struct {
	ID    string `yaml:"id" json:"id"`
	Emoji string `yaml:"emoji" json:"emoji"`
}

type Config struct {
	// Max is how many topics one person may pick.
	Max  int     `yaml:"max"`
	List []Topic `yaml:"list"`
}

// Validate checks the list at startup and fills in the default Max.
func (c *Config) Validate() error {
	if c.Max <= 0 {
		c.Max = 5
	}
	seen := map[string]bool{}
	for _, t := range c.List {
		if !idPattern.MatchString(t.ID) {
			return fmt.Errorf("topics: bad id %q (a-z, 0-9, _)", t.ID)
		}
		if seen[t.ID] {
			return fmt.Errorf("topics: %q is listed twice", t.ID)
		}
		seen[t.ID] = true
	}
	return nil
}

// Clean drops repeats and checks ids against the list and Max.
func (c Config) Clean(ids []string) ([]string, error) {
	known := make(map[string]bool, len(c.List))
	for _, t := range c.List {
		known[t.ID] = true
	}
	out := []string{}
	seen := map[string]bool{}
	for _, id := range ids {
		if !known[id] {
			return nil, ErrInvalid
		}
		if !seen[id] {
			seen[id] = true
			out = append(out, id)
		}
	}
	if len(out) > c.Max {
		return nil, ErrInvalid
	}
	return out, nil
}

// Handle: GET /v1/topics -> {"max": 5, "topics": [{"id", "emoji"}]}.
func (c Config) Handle(w http.ResponseWriter, r *http.Request) {
	list := c.List
	if list == nil {
		list = []Topic{}
	}
	w.Header().Set("Cache-Control", "public, max-age=300")
	httpx.JSON(w, http.StatusOK, map[string]any{"max": c.Max, "topics": list})
}

// Common counts the topics a and b share.
func Common(a, b []string) int {
	if len(a) == 0 || len(b) == 0 {
		return 0
	}
	in := make(map[string]bool, len(a))
	for _, t := range a {
		in[t] = true
	}
	n := 0
	for _, t := range b {
		if in[t] {
			n++
		}
	}
	return n
}
