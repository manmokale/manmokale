// Command placesdata builds internal/places/places.tsv.gz, the countries,
// states and cities people pick on their profile, from GeoNames
// (https://www.geonames.org, CC BY 4.0). To refresh it:
//
//	cd /tmp && curl -O https://download.geonames.org/export/dump/countryInfo.txt \
//	  -O https://download.geonames.org/export/dump/admin1CodesASCII.txt \
//	  -O https://download.geonames.org/export/dump/cities1000.zip && unzip cities1000.zip
//	cd backend && go run ./tools/placesdata -src /tmp
//
// Output lines (tab separated):
//
//	C <country code> <name>
//	S <country code> <state code> <name>
//	P <id> <country code> <state code> <name> <lat> <lng> <population>
package main

import (
	"bufio"
	"compress/gzip"
	"flag"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

func main() {
	src := flag.String("src", ".", "folder with the GeoNames files")
	out := flag.String("out", "internal/places/places.tsv.gz", "output file")
	flag.Parse()

	type country struct{ code, name string }
	type state struct{ country, code, name string }
	type place struct {
		id, country, state, name string
		lat, lng                 float64
		pop                      int
	}
	var countries []country
	var states []state
	var places []place

	each(filepath.Join(*src, "countryInfo.txt"), func(f []string) {
		if len(f) > 4 && !strings.HasPrefix(f[0], "#") {
			countries = append(countries, country{f[0], f[4]})
		}
	})
	known := map[string]bool{}
	each(filepath.Join(*src, "admin1CodesASCII.txt"), func(f []string) {
		cc, code, ok := strings.Cut(f[0], ".")
		if ok && len(f) > 1 {
			states = append(states, state{cc, code, f[1]})
			known[f[0]] = true
		}
	})
	skip := map[string]bool{"PPLX": true, "PPLH": true, "PPLQ": true, "PPLW": true}
	each(filepath.Join(*src, "cities1000.txt"), func(f []string) {
		if len(f) < 15 || skip[f[7]] || !known[f[8]+"."+f[10]] {
			return
		}
		lat, _ := strconv.ParseFloat(f[4], 64)
		lng, _ := strconv.ParseFloat(f[5], 64)
		pop, _ := strconv.Atoi(f[14])
		// The plain-letter name ("Thane", not "Thāne"): what people type.
		name := f[2]
		if name == "" {
			name = f[1]
		}
		places = append(places, place{f[0], f[8], f[10], name, lat, lng, pop})
	})
	// Keep only states and countries that have a city to pick.
	hasCity, hasState := map[string]bool{}, map[string]bool{}
	for _, p := range places {
		hasCity[p.country+"."+p.state] = true
		hasState[p.country] = true
	}
	sort.Slice(countries, func(i, j int) bool { return countries[i].name < countries[j].name })
	sort.Slice(states, func(i, j int) bool { return states[i].name < states[j].name })
	sort.Slice(places, func(i, j int) bool { return places[i].pop > places[j].pop })

	file, err := os.Create(*out)
	if err != nil {
		log.Fatal(err)
	}
	gz, _ := gzip.NewWriterLevel(file, gzip.BestCompression)
	w := bufio.NewWriter(gz)
	nc, ns := 0, 0
	for _, c := range countries {
		if hasState[c.code] {
			fmt.Fprintf(w, "C\t%s\t%s\n", c.code, c.name)
			nc++
		}
	}
	for _, s := range states {
		if hasCity[s.country+"."+s.code] {
			fmt.Fprintf(w, "S\t%s\t%s\t%s\n", s.country, s.code, s.name)
			ns++
		}
	}
	for _, p := range places {
		fmt.Fprintf(w, "P\t%s\t%s\t%s\t%s\t%.4f\t%.4f\t%d\n", p.id, p.country, p.state, p.name, p.lat, p.lng, p.pop)
	}
	if err := w.Flush(); err != nil {
		log.Fatal(err)
	}
	if err := gz.Close(); err != nil {
		log.Fatal(err)
	}
	if err := file.Close(); err != nil {
		log.Fatal(err)
	}
	log.Printf("%d countries, %d states, %d cities -> %s", nc, ns, len(places), *out)
}

func each(path string, fn func([]string)) {
	f, err := os.Open(path)
	if err != nil {
		log.Fatal(err)
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 1<<20), 1<<24)
	for sc.Scan() {
		fn(strings.Split(sc.Text(), "\t"))
	}
	if err := sc.Err(); err != nil {
		log.Fatal(err)
	}
}
