package themes

import (
	"testing"
	"time"
)

func TestActive(t *testing.T) {
	ist := time.FixedZone("IST", 5*3600+1800)
	c := Config{List: []Theme{{
		Name: "christmas",
		From: time.Date(2026, 12, 20, 0, 0, 0, 0, ist),
		To:   time.Date(2026, 12, 27, 0, 0, 0, 0, ist),
	}}}
	if err := c.Validate(); err != nil {
		t.Fatal(err)
	}
	if c.Active(time.Date(2026, 12, 25, 12, 0, 0, 0, ist)) == nil {
		t.Error("want christmas on the 25th")
	}
	if c.Active(time.Date(2026, 12, 27, 0, 0, 0, 0, ist)) != nil {
		t.Error("want nothing once it ends")
	}
	if c.Active(time.Date(2026, 12, 19, 23, 59, 0, 0, ist)) != nil {
		t.Error("want nothing before it starts")
	}
}
