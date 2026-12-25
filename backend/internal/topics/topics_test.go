package topics

import "testing"

func TestClean(t *testing.T) {
	c := Config{Max: 2, List: []Topic{{ID: "music"}, {ID: "cricket"}, {ID: "food"}}}
	if err := c.Validate(); err != nil {
		t.Fatal(err)
	}
	got, err := c.Clean([]string{"music", "music", "food"})
	if err != nil || len(got) != 2 || got[0] != "music" || got[1] != "food" {
		t.Errorf("got %v %v", got, err)
	}
	if _, err := c.Clean([]string{"music", "food", "cricket"}); err == nil {
		t.Error("want too many to fail")
	}
	if _, err := c.Clean([]string{"chess"}); err == nil {
		t.Error("want unknown to fail")
	}
	if got, err := c.Clean(nil); err != nil || len(got) != 0 {
		t.Errorf("want none to clear, got %v %v", got, err)
	}
	if Common([]string{"music", "food"}, []string{"food", "cricket"}) != 1 {
		t.Error("want one in common")
	}
}
