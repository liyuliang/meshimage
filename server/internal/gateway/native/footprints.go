package native

import (
	"math"
	"sort"
	"strings"

	"github.com/liyuliang/meshimage/server/internal/app/album"
)

type footprintCountryMeta struct {
	Code string `json:"code"`
	Name string `json:"name"`
}

type footprintCountryStat struct {
	Code          string  `json:"code"`
	Name          string  `json:"name"`
	TotalCities   int     `json:"total_cities"`
	VisitedCities int     `json:"visited_cities"`
	VisitedPct    float64 `json:"visited_pct"`
}

type footprintCityStat struct {
	City         string  `json:"city"`
	Country      string  `json:"country"`
	Lat          float64 `json:"lat"`
	Lng          float64 `json:"lng"`
	Count        int     `json:"count"`
	Level        int     `json:"level"`
	CoverAssetID int64   `json:"cover_asset_id,omitempty"`
}

type footprintResponse struct {
	Country       string                 `json:"country"`
	CountryName   string                 `json:"country_name"`
	TotalCities   int                    `json:"total_cities"`
	VisitedCities int                    `json:"visited_cities"`
	VisitedPct    float64                `json:"visited_pct"`
	TotalPhotos   int                    `json:"total_photos"`
	Countries     []footprintCountryStat `json:"countries"`
	Cities        []footprintCityStat    `json:"cities"`
	Baseline      []footprintCityStat    `json:"baseline"`
}

var countryNameToCode = map[string]footprintCountryMeta{
	"中国":   {Code: "CN", Name: "中国"},
	"日本":   {Code: "JP", Name: "日本"},
	"韩国":   {Code: "KR", Name: "韩国"},
	"新加坡":  {Code: "SG", Name: "新加坡"},
	"泰国":   {Code: "TH", Name: "泰国"},
	"英国":   {Code: "GB", Name: "英国"},
	"法国":   {Code: "FR", Name: "法国"},
	"美国":   {Code: "US", Name: "美国"},
	"澳大利亚": {Code: "AU", Name: "澳大利亚"},
}

var countryCodeOrder = []footprintCountryMeta{
	{Code: "CN", Name: "中国"},
	{Code: "JP", Name: "日本"},
	{Code: "KR", Name: "韩国"},
	{Code: "SG", Name: "新加坡"},
	{Code: "TH", Name: "泰国"},
	{Code: "US", Name: "美国"},
	{Code: "GB", Name: "英国"},
	{Code: "FR", Name: "法国"},
	{Code: "AU", Name: "澳大利亚"},
}

func parseCityEntry(rawName string) (countryCode, countryName, cityName string) {
	cleaned := strings.TrimSpace(rawName)
	if idx := strings.Index(cleaned, " ("); idx > 0 && strings.HasSuffix(cleaned, ")") {
		cleaned = strings.TrimSpace(cleaned[:idx])
	}
	if strings.Contains(cleaned, "·") {
		parts := strings.SplitN(cleaned, "·", 2)
		cPrefix := strings.TrimSpace(parts[0])
		city := strings.TrimSpace(parts[1])
		if meta, ok := countryNameToCode[cPrefix]; ok {
			return meta.Code, meta.Name, city
		}
		return "OTHER", cPrefix, city
	}
	if meta, ok := countryNameToCode[cleaned]; ok {
		return meta.Code, meta.Name, cleaned
	}
	return "", "", cleaned
}

func normalizeCityShortName(s string) string {
	s = strings.TrimSpace(s)
	s = strings.TrimSuffix(s, "市")
	return s
}

func footprintLevel(count int) int {
	switch {
	case count <= 0:
		return 0
	case count <= 5:
		return 1
	case count <= 20:
		return 2
	case count <= 100:
		return 3
	default:
		return 4
	}
}

func buildFootprintsResponse(assets []album.MediaAsset, reqCountry string) footprintResponse {
	country := strings.ToUpper(strings.TrimSpace(reqCountry))
	if country == "" {
		country = "CN"
	}

	type catalogCity struct {
		country string
		city    string
		lat     float64
		lng     float64
	}
	catalog := make([]catalogCity, 0, len(offlineCities))
	catalogByCountry := make(map[string][]catalogCity)
	catalogLookup := make(map[string]catalogCity)
	for _, oc := range offlineCities {
		cc, _, city := parseCityEntry(oc.name)
		if cc == "" || city == "" {
			continue
		}
		item := catalogCity{country: cc, city: city, lat: oc.lat, lng: oc.lng}
		catalog = append(catalog, item)
		catalogByCountry[cc] = append(catalogByCountry[cc], item)
		catalogLookup[cc+"|"+normalizeCityShortName(city)] = item
	}

	type aggKey struct {
		country string
		city    string
	}
	type aggVal struct {
		count        int
		lat          float64
		lng          float64
		coverAssetID int64
	}
	agg := make(map[aggKey]*aggVal)

	for i := range assets {
		a := &assets[i]
		if a.IsDeleted || a.IsPrivate {
			continue
		}
		loc := strings.TrimSpace(a.Location)
		if loc == "" && a.Latitude != nil && a.Longitude != nil {
			loc = lookupOfflineCityLocation(*a.Latitude, *a.Longitude)
		}
		if loc == "" {
			continue
		}
		cc, _, city := parseCityEntry(loc)
		if city == "" {
			continue
		}
		// Skip pure coordinate strings without resolved city name.
		if cc == "" && (strings.Contains(city, "°N") || strings.Contains(city, "°S")) {
			continue
		}
		if cc == "" {
			// Match against catalog by city name (defaulting to CN if matched).
			short := normalizeCityShortName(city)
			for _, meta := range countryCodeOrder {
				if cat, ok := catalogLookup[meta.Code+"|"+short]; ok {
					cc = cat.country
					city = cat.city
					break
				}
			}
			if cc == "" {
				cc = "CN"
			}
		} else if cat, ok := catalogLookup[cc+"|"+normalizeCityShortName(city)]; ok {
			city = cat.city
		}

		var lat, lng float64
		if a.Latitude != nil && a.Longitude != nil {
			lat = *a.Latitude
			lng = *a.Longitude
		} else if cat, ok := catalogLookup[cc+"|"+normalizeCityShortName(city)]; ok {
			lat = cat.lat
			lng = cat.lng
		}

		k := aggKey{country: cc, city: city}
		v, exists := agg[k]
		if !exists {
			v = &aggVal{lat: lat, lng: lng, coverAssetID: a.ID}
			agg[k] = v
		}
		v.count++
		if a.ID > v.coverAssetID {
			v.coverAssetID = a.ID
		}
		if v.lat == 0 && v.lng == 0 && (lat != 0 || lng != 0) {
			v.lat = lat
			v.lng = lng
		}
	}

	visitedByCountry := make(map[string]int)
	for k := range agg {
		visitedByCountry[k.country]++
	}

	countries := make([]footprintCountryStat, 0, len(countryCodeOrder)+1)
	totalAllCatalog := len(catalog)
	totalAllVisited := len(agg)
	for _, meta := range countryCodeOrder {
		tot := len(catalogByCountry[meta.Code])
		vis := visitedByCountry[meta.Code]
		if tot == 0 && vis == 0 {
			continue
		}
		if vis > tot && tot > 0 {
			tot = vis
		}
		pct := 0.0
		if tot > 0 {
			pct = math.Round(float64(vis)*1000.0/float64(tot)) / 10.0
		}
		countries = append(countries, footprintCountryStat{
			Code:          meta.Code,
			Name:          meta.Name,
			TotalCities:   tot,
			VisitedCities: vis,
			VisitedPct:    pct,
		})
	}
	allPct := 0.0
	if totalAllCatalog > 0 {
		allPct = math.Round(float64(totalAllVisited)*1000.0/float64(totalAllCatalog)) / 10.0
	}
	countries = append(countries, footprintCountryStat{
		Code:          "ALL",
		Name:          "全球",
		TotalCities:   totalAllCatalog,
		VisitedCities: totalAllVisited,
		VisitedPct:    allPct,
	})

	selectedName := "中国"
	selectedTotal := len(catalogByCountry["CN"])
	if country == "ALL" {
		selectedName = "全球"
		selectedTotal = totalAllCatalog
	} else {
		for _, c := range countries {
			if c.Code == country {
				selectedName = c.Name
				selectedTotal = c.TotalCities
				break
			}
		}
	}

	cities := make([]footprintCityStat, 0)
	totalPhotos := 0
	for k, v := range agg {
		if country != "ALL" && k.country != country {
			continue
		}
		totalPhotos += v.count
		cities = append(cities, footprintCityStat{
			City:         k.city,
			Country:      k.country,
			Lat:          v.lat,
			Lng:          v.lng,
			Count:        v.count,
			Level:        footprintLevel(v.count),
			CoverAssetID: v.coverAssetID,
		})
	}
	sort.Slice(cities, func(i, j int) bool {
		if cities[i].Count != cities[j].Count {
			return cities[i].Count > cities[j].Count
		}
		return cities[i].City < cities[j].City
	})

	visitedCount := len(cities)
	if visitedCount > selectedTotal {
		selectedTotal = visitedCount
	}
	visitedPct := 0.0
	if selectedTotal > 0 {
		visitedPct = math.Round(float64(visitedCount)*1000.0/float64(selectedTotal)) / 10.0
	}

	// Baseline catalog cities for the selected country (including unvisited ones for map rendering).
	visitedMap := make(map[string]footprintCityStat, len(cities))
	for _, c := range cities {
		visitedMap[c.Country+"|"+normalizeCityShortName(c.City)] = c
	}
	baseline := make([]footprintCityStat, 0)
	for _, item := range catalog {
		if country != "ALL" && item.country != country {
			continue
		}
		if hit, ok := visitedMap[item.country+"|"+normalizeCityShortName(item.city)]; ok {
			baseline = append(baseline, hit)
		} else {
			baseline = append(baseline, footprintCityStat{
				City:    item.city,
				Country: item.country,
				Lat:     item.lat,
				Lng:     item.lng,
				Count:   0,
				Level:   0,
			})
		}
	}

	return footprintResponse{
		Country:       country,
		CountryName:   selectedName,
		TotalCities:   selectedTotal,
		VisitedCities: visitedCount,
		VisitedPct:    visitedPct,
		TotalPhotos:   totalPhotos,
		Countries:     countries,
		Cities:        cities,
		Baseline:      baseline,
	}
}
