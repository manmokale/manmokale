// Package places is the countries, states and cities people pick for their
// profile. The data is GeoNames (https://www.geonames.org, CC BY 4.0), built
// into the binary by tools/placesdata: cities of 1,000 people or more.
package places

import (
	"bufio"
	"bytes"
	"compress/gzip"
	_ "embed"
	"fmt"
	"math"
	"net/http"
	"strconv"
	"strings"

	"github.com/pavanyewale/manmokale/backend/internal/httpx"
)

//go:embed places.tsv.gz
var raw []byte

type Country struct {
	Code string `json:"code"`
	Name string `json:"name"`
}

type State struct {
	Code string `json:"code"`
	Name string `json:"name"`
}

// City is one pickable place; Country and State are codes.
type City struct {
	ID      int     `json:"id"`
	Name    string  `json:"name"`
	Country string  `json:"-"`
	State   string  `json:"-"`
	Lat     float64 `json:"-"`
	Lng     float64 `json:"-"`
	Pop     int     `json:"-"`
	lower   string
}

// Place is a city with its state and country spelled out, as profiles show it.
type Place struct {
	ID          int    `json:"id"`
	City        string `json:"city"`
	StateCode   string `json:"state_code"`
	State       string `json:"state"`
	CountryCode string `json:"country_code"`
	Country     string `json:"country"`
}

// Data is the loaded lists, read-only after Load.
type Data struct {
	countries []Country
	country   map[string]string  // code -> name
	states    map[string][]State // country -> states, by name
	state     map[string]string  // "IN.16" -> name
	cities    map[string][]*City // "IN.16" -> cities, biggest first
	byID      map[int]*City
	all       []*City
}

// Load reads the built-in data (about 160k cities; a fraction of a second).
func Load() (*Data, error) {
	zr, err := gzip.NewReader(bytes.NewReader(raw))
	if err != nil {
		return nil, fmt.Errorf("places: %w", err)
	}
	d := &Data{
		country: map[string]string{}, states: map[string][]State{}, state: map[string]string{},
		cities: map[string][]*City{}, byID: map[int]*City{},
	}
	sc := bufio.NewScanner(zr)
	for sc.Scan() {
		f := strings.Split(sc.Text(), "\t")
		switch {
		case f[0] == "C" && len(f) == 3:
			d.countries = append(d.countries, Country{f[1], f[2]})
			d.country[f[1]] = f[2]
		case f[0] == "S" && len(f) == 4:
			d.states[f[1]] = append(d.states[f[1]], State{f[2], f[3]})
			d.state[f[1]+"."+f[2]] = f[3]
		case f[0] == "P" && len(f) == 8:
			id, _ := strconv.Atoi(f[1])
			lat, _ := strconv.ParseFloat(f[5], 64)
			lng, _ := strconv.ParseFloat(f[6], 64)
			pop, _ := strconv.Atoi(f[7])
			c := &City{ID: id, Country: f[2], State: f[3], Name: f[4], Lat: lat, Lng: lng, Pop: pop,
				lower: strings.ToLower(f[4])}
			key := c.Country + "." + c.State
			d.cities[key] = append(d.cities[key], c) // the file is biggest first
			d.byID[id] = c
			d.all = append(d.all, c)
		}
	}
	if err := sc.Err(); err != nil {
		return nil, fmt.Errorf("places: %w", err)
	}
	if len(d.all) == 0 {
		return nil, fmt.Errorf("places: no cities in the built-in data")
	}
	return d, nil
}

// Place spells out city id, or nil if there is no such city.
func (d *Data) Place(id int) *Place {
	if d == nil {
		return nil
	}
	c := d.byID[id]
	if c == nil {
		return nil
	}
	return &Place{ID: c.ID, City: c.Name, StateCode: c.State, State: d.state[c.Country+"."+c.State],
		CountryCode: c.Country, Country: d.country[c.Country]}
}

// Cities in country and state matching q (start of a word first), biggest
// first, at most limit.
func (d *Data) Cities(country, state, q string, limit int) []City {
	list := d.cities[country+"."+state]
	q = strings.ToLower(strings.TrimSpace(q))
	out := []City{}
	if q == "" {
		for _, c := range list {
			if len(out) == limit {
				break
			}
			out = append(out, *c)
		}
		return out
	}
	var later []City
	for _, c := range list {
		switch {
		case strings.HasPrefix(c.lower, q):
			out = append(out, *c)
		case strings.Contains(c.lower, " "+q) || strings.Contains(c.lower, "-"+q):
			later = append(later, *c)
		}
		if len(out) == limit {
			return out
		}
	}
	out = append(out, later...)
	if len(out) > limit {
		out = out[:limit]
	}
	return out
}

// Nearest is the biggest-nearby city to lat, lng within maxKm: the closest,
// unless a much bigger city is almost as close (a suburb names the town).
func (d *Data) Nearest(lat, lng, maxKm float64) *City {
	var best *City
	bestKm := maxKm
	for _, c := range d.all {
		// Cheap box test first: a degree of latitude is about 111 km.
		if math.Abs(c.Lat-lat) > maxKm/111 {
			continue
		}
		if km := distanceKm(lat, lng, c.Lat, c.Lng); km < bestKm {
			best, bestKm = c, km
		}
	}
	if best == nil {
		return nil
	}
	// Prefer a city ten times bigger within 15 km more, so a suburb's
	// people get their city ("Pune", not a ward of it).
	for _, c := range d.cities[best.Country+"."+best.State] {
		if c.Pop < best.Pop*10 {
			break
		}
		if distanceKm(lat, lng, c.Lat, c.Lng) < bestKm+15 {
			return c
		}
	}
	return best
}

func distanceKm(lat1, lng1, lat2, lng2 float64) float64 {
	const r = 6371
	p1, p2 := lat1*math.Pi/180, lat2*math.Pi/180
	dp, dl := (lat2-lat1)*math.Pi/180, (lng2-lng1)*math.Pi/180
	a := math.Sin(dp/2)*math.Sin(dp/2) + math.Cos(p1)*math.Cos(p2)*math.Sin(dl/2)*math.Sin(dl/2)
	return 2 * r * math.Asin(math.Sqrt(a))
}

// HandleCountries: GET /v1/places/countries
func (d *Data) HandleCountries(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "public, max-age=86400")
	httpx.JSON(w, http.StatusOK, map[string]any{"countries": d.countries})
}

// HandleStates: GET /v1/places/states?country=IN
func (d *Data) HandleStates(w http.ResponseWriter, r *http.Request) {
	list := d.states[r.URL.Query().Get("country")]
	if list == nil {
		list = []State{}
	}
	w.Header().Set("Cache-Control", "public, max-age=86400")
	httpx.JSON(w, http.StatusOK, map[string]any{"states": list})
}

// HandleCities: GET /v1/places/cities?country=IN&state=16&q=pu (at most 50).
func (d *Data) HandleCities(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	w.Header().Set("Cache-Control", "public, max-age=86400")
	httpx.JSON(w, http.StatusOK, map[string]any{
		"cities": d.Cities(q.Get("country"), q.Get("state"), q.Get("q"), 50),
	})
}
