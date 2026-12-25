package places

import "testing"

func TestPlaces(t *testing.T) {
	d, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	got := d.Cities("IN", "16", "pun", 5)
	if len(got) == 0 || got[0].Name != "Pune" {
		t.Fatalf("want Pune first for \"pun\" in Maharashtra, got %v", got)
	}
	p := d.Place(got[0].ID)
	if p == nil || p.State != "Maharashtra" || p.Country != "India" {
		t.Fatalf("got %+v", p)
	}
	// A point in Pune's Kothrud: Pune, not a ward of it.
	if c := d.Nearest(18.5074, 73.8077, 75); c == nil || c.Name != "Pune" {
		t.Fatalf("want Pune near Kothrud, got %+v", c)
	}
	if c := d.Nearest(0, -30, 75); c != nil {
		t.Fatalf("want nothing mid-Atlantic, got %+v", c)
	}
}
