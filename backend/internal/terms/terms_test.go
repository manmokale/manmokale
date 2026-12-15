package terms

import (
	"strings"
	"testing"
)

// The shipped terms load, and every placeholder is filled in.
func TestLoadShippedTerms(t *testing.T) {
	tc, err := Load("../../config/terms.yaml", map[string]string{
		"app": "Manmokale", "min_age": "18",
		"talk_cut": "30", "talk_keep": "70", "gift_cut": "30", "gift_keep": "70",
	})
	if err != nil {
		t.Fatal(err)
	}
	if tc.Version < 1 {
		t.Fatalf("version %d", tc.Version)
	}
	for lang, d := range tc.Languages {
		all := d.Title + d.Intro
		for _, s := range d.Sections {
			all += s.Heading + s.Body
		}
		if strings.Contains(all, "{") {
			t.Errorf("%s: a placeholder is left unfilled", lang)
		}
		if !strings.Contains(all, "30%") || !strings.Contains(all, "18") {
			t.Errorf("%s: the platform fee or minimum age is missing", lang)
		}
	}
}

func TestReflow(t *testing.T) {
	in := "One line\n  wrapped here.\n\nList:\n• first\n  item\n• second"
	want := "One line wrapped here.\n\nList:\n• first item\n• second"
	if got := reflow(in); got != want {
		t.Fatalf("got %q", got)
	}
}
