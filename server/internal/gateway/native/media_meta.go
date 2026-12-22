package native

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"image"
	"image/draw"
	_ "image/gif"
	"image/jpeg"
	_ "image/png"
	"io"
	"math"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/liyuliang/meshimage/server/internal/app/album"
	"github.com/liyuliang/meshimage/server/internal/control/migrator"
	"github.com/liyuliang/meshimage/server/internal/driver"
)

type cityGeo struct {
	name string
	lat  float64
	lng  float64
}

var offlineCities = []cityGeo{
	{"中国 · 北京市", 39.9042, 116.4074},
	{"中国 · 上海市", 31.2304, 121.4737},
	{"中国 · 广州市", 23.1291, 113.2644},
	{"中国 · 深圳市", 22.5431, 114.0579},
	{"中国 · 杭州市", 30.2741, 120.1551},
	{"中国 · 成都市", 30.5728, 104.0668},
	{"中国 · 武汉市", 30.5928, 114.3055},
	{"中国 · 南京市", 32.0603, 118.7969},
	{"中国 · 西安市", 34.3416, 108.9398},
	{"中国 · 重庆市", 29.5630, 106.5516},
	{"中国 · 苏州市", 31.2989, 120.5853},
	{"中国 · 天津市", 39.3434, 117.3616},
	{"中国 · 长沙市", 28.2282, 112.9388},
	{"中国 · 郑州市", 34.7466, 113.6253},
	{"中国 · 青岛市", 36.0671, 120.3826},
	{"中国 · 厦门市", 24.4798, 118.0894},
	{"中国 · 合肥市", 31.8206, 117.2272},
	{"中国 · 昆明市", 24.8801, 102.8329},
	{"中国 · 沈阳市", 41.8057, 123.4315},
	{"中国 · 大连市", 38.9140, 121.6147},
	{"中国 · 福州市", 26.0745, 119.2965},
	{"中国 · 济南市", 36.6512, 117.1201},
	{"中国 · 宁波市", 29.8683, 121.5440},
	{"中国 · 无锡市", 31.4912, 120.3119},
	{"中国 · 东莞市", 23.0207, 113.7518},
	{"中国 · 佛山市", 23.0215, 113.1214},
	{"中国 · 海口市", 20.0440, 110.1983},
	{"中国 · 三亚市", 18.2528, 109.5119},
	{"中国 · 珠海市", 22.2710, 113.5767},
	{"中国 · 贵阳市", 26.6477, 106.6302},
	{"中国 · 南宁市", 22.8170, 108.3665},
	{"中国 · 哈尔滨市", 45.8038, 126.5350},
	{"中国 · 长春市", 43.8171, 125.3235},
	{"中国 · 石家庄市", 38.0428, 114.5149},
	{"中国 · 太原市", 37.8706, 112.5489},
	{"中国 · 乌鲁木齐市", 43.8256, 87.6168},
	{"中国 · 拉萨市", 29.6500, 91.1000},
	{"中国 · 香港", 22.3193, 114.1694},
	{"中国 · 澳门", 22.1987, 113.5439},
	{"中国 · 台北市", 25.0330, 121.5654},
	{"日本 · 东京", 35.6762, 139.6503},
	{"日本 · 大阪", 34.6937, 135.5023},
	{"韩国 · 首尔", 37.5665, 126.9780},
	{"新加坡", 1.3521, 103.8198},
	{"泰国 · 曼谷", 13.7563, 100.5018},
	{"英国 · 伦敦", 51.5072, -0.1276},
	{"法国 · 巴黎", 48.8566, 2.3522},
	{"美国 · 纽约", 40.7128, -74.0060},
	{"美国 · 旧金山", 37.7749, -122.4194},
	{"美国 · 洛杉矶", 34.0522, -118.2437},
	{"澳大利亚 · 悉尼", -33.8688, 151.2093},
}

func formatGPSCoordsText(lat, lng float64) string {
	ns := "N"
	if lat < 0 {
		ns = "S"
	}
	ew := "E"
	if lng < 0 {
		ew = "W"
	}
	return fmt.Sprintf("%.4f°%s, %.4f°%s", math.Abs(lat), ns, math.Abs(lng), ew)
}

func lookupOfflineCityLocation(lat, lng float64) string {
	if math.Abs(lat) < 0.0001 && math.Abs(lng) < 0.0001 {
		return ""
	}
	bestDist := 999999.0
	bestName := ""
	for _, c := range offlineCities {
		dLat := lat - c.lat
		dLng := (lng - c.lng) * math.Cos(lat*math.Pi/180.0)
		d := math.Hypot(dLat, dLng)
		if d < bestDist {
			bestDist = d
			bestName = c.name
		}
	}
	coords := formatGPSCoordsText(lat, lng)
	// Within ~0.65 degrees (~70km) of city center
	if bestName != "" && bestDist <= 0.65 {
		return fmt.Sprintf("%s (%s)", bestName, coords)
	}
	return coords
}

type tiffVal struct {
	uintVal   uint32
	hasUint   bool
	asciiVal  string
	rationals []float64
}

func extractMetadataFromBytes(raw []byte, filename, mediaType string) album.CommitRequest {
	var out album.CommitRequest
	if len(raw) < 12 {
		return out
	}
	exifMap := map[string]any{}
	orientation := uint32(1)

	if raw[0] == 0xFF && raw[1] == 0xD8 {
		out.Format = "JPEG"
		out.MimeType = "image/jpeg"
		orientation = parseJPEGBytes(raw, &out, exifMap)
	} else if len(raw) >= 24 && bytes.HasPrefix(raw, []byte{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}) {
		out.Format = "PNG"
		out.MimeType = "image/png"
		out.Width = int(binary.BigEndian.Uint32(raw[16:20]))
		out.Height = int(binary.BigEndian.Uint32(raw[20:24]))
	} else if len(raw) >= 10 && (bytes.HasPrefix(raw, []byte("GIF87a")) || bytes.HasPrefix(raw, []byte("GIF89a"))) {
		out.Format = "GIF"
		out.MimeType = "image/gif"
		out.Width = int(binary.LittleEndian.Uint16(raw[6:8]))
		out.Height = int(binary.LittleEndian.Uint16(raw[8:10]))
	} else if len(raw) >= 30 && string(raw[:4]) == "RIFF" && string(raw[8:12]) == "WEBP" {
		out.Format = "WEBP"
		out.MimeType = "image/webp"
		out.Width, out.Height = parseWebPDims(raw)
	} else if isISOBMFF(raw) || strings.EqualFold(mediaType, "video") {
		parseISOBMFFBytes(raw, &out, exifMap)
	}

	if orientation >= 5 && orientation <= 8 && out.Width > 0 && out.Height > 0 {
		out.Width, out.Height = out.Height, out.Width
	}
	if out.Latitude != nil && out.Longitude != nil {
		exifMap["latitude"] = *out.Latitude
		exifMap["longitude"] = *out.Longitude
		if out.Location == "" {
			out.Location = lookupOfflineCityLocation(*out.Latitude, *out.Longitude)
		}
	}
	if len(exifMap) > 0 {
		if b, err := json.Marshal(exifMap); err == nil {
			out.ExifJSON = string(b)
		}
	}
	return out
}

func parseJPEGBytes(raw []byte, out *album.CommitRequest, exifMap map[string]any) uint32 {
	orientation := uint32(1)
	pos := 2
	for pos+2 <= len(raw) {
		for pos < len(raw) && raw[pos] != 0xFF {
			pos++
		}
		for pos < len(raw) && raw[pos] == 0xFF {
			pos++
		}
		if pos >= len(raw) {
			break
		}
		marker := raw[pos]
		pos++
		if marker == 0xD9 || marker == 0xDA {
			break
		}
		if marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) {
			continue
		}
		if pos+2 > len(raw) {
			break
		}
		segLen := int(binary.BigEndian.Uint16(raw[pos : pos+2]))
		if segLen < 2 || pos+segLen > len(raw) {
			break
		}
		seg := raw[pos+2 : pos+segLen]
		if marker == 0xE1 && len(seg) >= 6 && bytes.HasPrefix(seg, []byte("Exif\x00\x00")) {
			if ori := parseTIFFBytes(seg[6:], out, exifMap); ori > 0 {
				orientation = ori
			}
		} else if marker == 0xE1 && bytes.Contains(seg, []byte("ns.adobe.com/xap/1.0/")) {
			parseXMPGeo(seg, out)
		} else if marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC {
			if len(seg) >= 5 && out.Width == 0 && out.Height == 0 {
				out.Height = int(binary.BigEndian.Uint16(seg[1:3]))
				out.Width = int(binary.BigEndian.Uint16(seg[3:5]))
			}
		}
		pos += segLen
	}
	return orientation
}

func parseTIFFBytes(tiff []byte, out *album.CommitRequest, exifMap map[string]any) uint32 {
	if len(tiff) < 8 {
		return 0
	}
	var bo binary.ByteOrder
	if tiff[0] == 'I' && tiff[1] == 'I' {
		bo = binary.LittleEndian
	} else if tiff[0] == 'M' && tiff[1] == 'M' {
		bo = binary.BigEndian
	} else {
		return 0
	}
	if bo.Uint16(tiff[2:4]) != 0x002A {
		return 0
	}
	ifd0Off := int(bo.Uint32(tiff[4:8]))
	ifd0 := readTIFFIFD(tiff, bo, ifd0Off)

	if v, ok := ifd0[0x010F]; ok && v.asciiVal != "" {
		exifMap["make"] = v.asciiVal
	}
	if v, ok := ifd0[0x0110]; ok && v.asciiVal != "" {
		exifMap["model"] = v.asciiVal
	}
	var orientation uint32 = 1
	if v, ok := ifd0[0x0112]; ok && v.hasUint {
		orientation = v.uintVal
		exifMap["orientation"] = orientation
	}
	if ptr, ok := ifd0[0x8769]; ok && ptr.hasUint {
		exTags := readTIFFIFD(tiff, bo, int(ptr.uintVal))
		if dt := parseEXIFTimestamp(exTags[0x9003].asciiVal); dt != nil {
			out.CapturedAt = dt
		} else if dt := parseEXIFTimestamp(exTags[0x9004].asciiVal); dt != nil {
			out.CapturedAt = dt
		}
		if lens := exTags[0xA434].asciiVal; lens != "" {
			exifMap["lens_model"] = lens
		}
	}
	if out.CapturedAt == nil {
		if dt := parseEXIFTimestamp(ifd0[0x0132].asciiVal); dt != nil {
			out.CapturedAt = dt
		}
	}
	if ptr, ok := ifd0[0x8825]; ok && ptr.hasUint {
		gps := readTIFFIFD(tiff, bo, int(ptr.uintVal))
		latRef := strings.ToUpper(gps[0x0001].asciiVal)
		lngRef := strings.ToUpper(gps[0x0003].asciiVal)
		latVals := gps[0x0002].rationals
		lngVals := gps[0x0004].rationals
		if len(latVals) >= 3 && len(lngVals) >= 3 {
			lat := latVals[0] + latVals[1]/60.0 + latVals[2]/3600.0
			lng := lngVals[0] + lngVals[1]/60.0 + lngVals[2]/3600.0
			if latRef == "S" {
				lat = -lat
			}
			if lngRef == "W" {
				lng = -lng
			}
			if !math.IsNaN(lat) && !math.IsNaN(lng) && lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180 && (math.Abs(lat) > 0.0001 || math.Abs(lng) > 0.0001) {
				out.Latitude = &lat
				out.Longitude = &lng
			}
		}
	}
	return orientation
}

func readTIFFIFD(tiff []byte, bo binary.ByteOrder, off int) map[uint16]tiffVal {
	res := make(map[uint16]tiffVal)
	if off < 0 || off+2 > len(tiff) {
		return res
	}
	cnt := int(bo.Uint16(tiff[off : off+2]))
	entry := off + 2
	for i := 0; i < cnt && entry+12 <= len(tiff); i, entry = i+1, entry+12 {
		tag := bo.Uint16(tiff[entry : entry+2])
		typ := bo.Uint16(tiff[entry+2 : entry+4])
		valCnt := int(bo.Uint32(tiff[entry+4 : entry+8]))
		switch {
		case typ == 3 && valCnt == 1:
			res[tag] = tiffVal{uintVal: uint32(bo.Uint16(tiff[entry+8 : entry+10])), hasUint: true}
		case typ == 4 && valCnt == 1:
			res[tag] = tiffVal{uintVal: bo.Uint32(tiff[entry+8 : entry+12]), hasUint: true}
		case typ == 2 && valCnt > 0 && valCnt <= 128:
			sOff := entry + 8
			if valCnt > 4 {
				sOff = int(bo.Uint32(tiff[entry+8 : entry+12]))
			}
			if sOff >= 0 && sOff+valCnt <= len(tiff) {
				s := strings.TrimSpace(strings.ReplaceAll(string(tiff[sOff:sOff+valCnt]), "\x00", ""))
				res[tag] = tiffVal{asciiVal: s}
			}
		case (typ == 5 || typ == 10) && valCnt > 0 && valCnt <= 8:
			rOff := int(bo.Uint32(tiff[entry+8 : entry+12]))
			if rOff >= 0 && rOff+valCnt*8 <= len(tiff) {
				rats := make([]float64, 0, valCnt)
				for r := 0; r < valCnt; r++ {
					bPos := rOff + r*8
					if typ == 10 {
						num := int32(bo.Uint32(tiff[bPos : bPos+4]))
						den := int32(bo.Uint32(tiff[bPos+4 : bPos+8]))
						if den == 0 {
							rats = append(rats, 0)
						} else {
							rats = append(rats, float64(num)/float64(den))
						}
					} else {
						num := bo.Uint32(tiff[bPos : bPos+4])
						den := bo.Uint32(tiff[bPos+4 : bPos+8])
						if den == 0 {
							rats = append(rats, 0)
						} else {
							rats = append(rats, float64(num)/float64(den))
						}
					}
				}
				res[tag] = tiffVal{rationals: rats}
			}
		}
	}
	return res
}

var exifDateRe = regexp.MustCompile(`^(\d{4})[:\-](\d{2})[:\-](\d{2})[ T](\d{2}):(\d{2}):(\d{2})`)

func parseEXIFTimestamp(raw string) *time.Time {
	if len(raw) < 19 {
		return nil
	}
	m := exifDateRe.FindStringSubmatch(raw)
	if len(m) != 7 {
		return nil
	}
	yr, _ := strconv.Atoi(m[1])
	mo, _ := strconv.Atoi(m[2])
	dy, _ := strconv.Atoi(m[3])
	hr, _ := strconv.Atoi(m[4])
	mi, _ := strconv.Atoi(m[5])
	sc, _ := strconv.Atoi(m[6])
	if yr < 1980 || yr > 2100 || mo < 1 || mo > 12 || dy < 1 || dy > 31 {
		return nil
	}
	t := time.Date(yr, time.Month(mo), dy, hr, mi, sc, 0, time.UTC)
	return &t
}

var xmpLatRe = regexp.MustCompile(`exif:GPSLatitude[=>"\s]+([0-9]+),([0-9.]+)([NS])`)
var xmpLngRe = regexp.MustCompile(`exif:GPSLongitude[=>"\s]+([0-9]+),([0-9.]+)([EW])`)

func parseXMPGeo(seg []byte, out *album.CommitRequest) {
	if out.Latitude != nil && out.Longitude != nil {
		return
	}
	text := string(seg)
	ml := xmpLatRe.FindStringSubmatch(text)
	mg := xmpLngRe.FindStringSubmatch(text)
	if len(ml) == 4 && len(mg) == 4 {
		latD, _ := strconv.ParseFloat(ml[1], 64)
		latM, _ := strconv.ParseFloat(ml[2], 64)
		lngD, _ := strconv.ParseFloat(mg[1], 64)
		lngM, _ := strconv.ParseFloat(mg[2], 64)
		lat := latD + latM/60.0
		lng := lngD + lngM/60.0
		if ml[3] == "S" {
			lat = -lat
		}
		if mg[3] == "W" {
			lng = -lng
		}
		if math.Abs(lat) > 0.0001 || math.Abs(lng) > 0.0001 {
			out.Latitude = &lat
			out.Longitude = &lng
		}
	}
}

func parseWebPDims(raw []byte) (int, int) {
	if len(raw) < 30 {
		return 0, 0
	}
	chunk := string(raw[12:16])
	if chunk == "VP8X" {
		w := 1 + (int(raw[24]) | int(raw[25])<<8 | int(raw[26])<<16)
		h := 1 + (int(raw[27]) | int(raw[28])<<8 | int(raw[29])<<16)
		return w, h
	}
	if chunk == "VP8 " {
		w := int(binary.LittleEndian.Uint16(raw[26:28])) & 0x3FFF
		h := int(binary.LittleEndian.Uint16(raw[28:30])) & 0x3FFF
		return w, h
	}
	return 0, 0
}

func isISOBMFF(raw []byte) bool {
	if len(raw) < 8 {
		return false
	}
	tag := string(raw[4:8])
	return tag == "ftyp" || tag == "moov" || tag == "mdat" || tag == "free" || tag == "wide"
}

var iso6709Re = regexp.MustCompile(`([+-]\d{1,3}\.\d+)([+-]\d{1,3}\.\d+)`)

func parseISOBMFFBytes(raw []byte, out *album.CommitRequest, exifMap map[string]any) {
	if len(raw) >= 12 && string(raw[4:8]) == "ftyp" {
		brand := strings.TrimSpace(string(raw[8:12]))
		switch brand {
		case "qt":
			out.Format, out.MimeType = "MOV", "video/quicktime"
		case "heic", "heix", "heim", "heis":
			out.Format, out.MimeType = "HEIC", "image/heic"
		case "mif1", "msf1", "heif":
			out.Format, out.MimeType = "HEIF", "image/heif"
		default:
			out.Format, out.MimeType = "MP4", "video/mp4"
		}
	}
	scanISOBMFF(raw, 0, len(raw), 0, out, exifMap)
	// Fallback scan for embedded Exif in HEIC/HEIF or ©xyz ISO-6709 GPS inside metadata atoms
	if out.Latitude == nil || out.Longitude == nil {
		if idx := bytes.Index(raw, []byte("Exif\x00\x00")); idx >= 0 && idx+14 <= len(raw) {
			parseTIFFBytes(raw[idx+6:], out, exifMap)
		}
	}
	if out.Latitude == nil || out.Longitude == nil {
		if idx := bytes.Index(raw, []byte("\xa9xyz")); idx >= 0 && idx+8 <= len(raw) {
			end := idx + 64
			if end > len(raw) {
				end = len(raw)
			}
			if m := iso6709Re.FindStringSubmatch(string(raw[idx:end])); len(m) == 3 {
				lat, err1 := strconv.ParseFloat(m[1], 64)
				lng, err2 := strconv.ParseFloat(m[2], 64)
				if err1 == nil && err2 == nil && lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180 && (math.Abs(lat) > 0.0001 || math.Abs(lng) > 0.0001) {
					out.Latitude = &lat
					out.Longitude = &lng
				}
			}
		}
	}
}

func scanISOBMFF(raw []byte, start, end, depth int, out *album.CommitRequest, exifMap map[string]any) {
	if depth > 5 {
		return
	}
	pos := start
	for pos+8 <= end {
		sz := int(binary.BigEndian.Uint32(raw[pos : pos+4]))
		typ := string(raw[pos+4 : pos+8])
		hdr := 8
		if sz == 1 {
			if pos+16 > end {
				break
			}
			ext := binary.BigEndian.Uint64(raw[pos+8 : pos+16])
			if ext < 16 || ext > 0x7FFFFFFF {
				break
			}
			sz = int(ext)
			hdr = 16
		} else if sz == 0 {
			sz = end - pos
		}
		if sz < hdr || pos+sz > end {
			break
		}
		cStart, bEnd := pos+hdr, pos+sz
		switch typ {
		case "moov", "trak", "udta":
			scanISOBMFF(raw, cStart, bEnd, depth+1, out, exifMap)
		case "meta":
			if cStart+4 < bEnd {
				scanISOBMFF(raw, cStart+4, bEnd, depth+1, out, exifMap)
			}
		case "mvhd":
			if cStart+20 <= bEnd {
				ver := raw[cStart]
				var secs uint64
				if ver == 0 {
					secs = uint64(binary.BigEndian.Uint32(raw[cStart+4 : cStart+8]))
					ts := binary.BigEndian.Uint32(raw[cStart+12 : cStart+16])
					dur := binary.BigEndian.Uint32(raw[cStart+16 : cStart+20])
					if ts > 0 && dur > 0 {
						out.DurationMs = int((uint64(dur) * 1000) / uint64(ts))
					}
				} else if ver == 1 && cStart+32 <= bEnd {
					secs = binary.BigEndian.Uint64(raw[cStart+4 : cStart+12])
					ts := binary.BigEndian.Uint32(raw[cStart+20 : cStart+24])
					dur := binary.BigEndian.Uint64(raw[cStart+24 : cStart+32])
					if ts > 0 && dur > 0 {
						out.DurationMs = int((dur * 1000) / uint64(ts))
					}
				}
				if secs > 0 && out.CapturedAt == nil {
					t := time.Date(1904, 1, 1, 0, 0, 0, 0, time.UTC).Add(time.Duration(secs) * time.Second)
					if t.Year() >= 1990 && t.Year() <= 2100 {
						out.CapturedAt = &t
					}
				}
			}
		case "tkhd":
			if cStart < bEnd {
				ver := raw[cStart]
				whOff := cStart + 76
				if ver == 1 {
					whOff = cStart + 88
				}
				if whOff+8 <= bEnd {
					w := int(binary.BigEndian.Uint32(raw[whOff:whOff+4]) >> 16)
					h := int(binary.BigEndian.Uint32(raw[whOff+4:whOff+8]) >> 16)
					if w > 0 && h > 0 && w*h > out.Width*out.Height {
						out.Width, out.Height = w, h
					}
				}
			}
		}
		pos = bEnd
	}
}

type thumbCacheStore struct {
	mu    sync.Mutex
	order []string
	items map[string][]byte
}

var generatedThumbCache = &thumbCacheStore{
	items: make(map[string][]byte),
}

func (c *thumbCacheStore) get(key string) ([]byte, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	b, ok := c.items[key]
	return b, ok
}

func (c *thumbCacheStore) put(key string, data []byte) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if _, exists := c.items[key]; !exists {
		if len(c.order) >= 192 {
			oldest := c.order[0]
			c.order = c.order[1:]
			delete(c.items, oldest)
		}
		c.order = append(c.order, key)
	}
	c.items[key] = data
}

func serveGeneratedThumbnail(w http.ResponseWriter, r *http.Request, svc *migrator.Service, asset *album.MediaAsset, variant string) bool {
	if svc == nil || asset == nil || asset.PrimaryObjectHash == "" {
		return false
	}
	if strings.EqualFold(string(asset.MediaType), "video") {
		return false
	}
	maxSide := 320
	if variant == "thumb_md" {
		maxSide = 960
	}
	ownerNS := album.UserNamespace(asset.OwnerID)
	cacheKey := ownerNS + ":" + asset.PrimaryObjectHash + "_" + variant
	if cached, ok := generatedThumbCache.get(cacheKey); ok {
		w.Header().Set("Content-Type", "image/jpeg")
		w.Header().Set("Cache-Control", "public, max-age=86400")
		w.Header().Set("Content-Length", strconv.Itoa(len(cached)))
		_, _ = w.Write(cached)
		return true
	}

	meta, ok := svc.GetObjectMetaInNamespace(ownerNS, asset.PrimaryObjectHash)
	if !ok || meta.SizeBytes <= 0 || meta.SizeBytes > 24*1024*1024 {
		return false
	}
	rc, _, err := svc.GetObjectRangeInNamespace(r.Context(), ownerNS, migrator.ObjectFolderOriginals, asset.PrimaryObjectHash, r.URL.Query().Get("region"), nil)
	if err != nil {
		return false
	}
	defer rc.Close()

	raw, err := io.ReadAll(io.LimitReader(rc, 24*1024*1024))
	if err != nil || len(raw) < 16 {
		return false
	}
	img, _, err := image.Decode(bytes.NewReader(raw))
	if err != nil {
		return false
	}
	if len(raw) >= 12 && raw[0] == 0xFF && raw[1] == 0xD8 {
		exifMap := map[string]any{}
		var tmp album.CommitRequest
		ori := parseJPEGBytes(raw, &tmp, exifMap)
		img = applyOrientation(img, ori)
	}
	resized := resizeMaxEdge(img, maxSide)
	var outBuf bytes.Buffer
	if err := jpeg.Encode(&outBuf, resized, &jpeg.Options{Quality: 78}); err != nil {
		return false
	}
	tb := outBuf.Bytes()
	generatedThumbCache.put(cacheKey, tb)
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Cache-Control", "public, max-age=86400")
	w.Header().Set("Content-Length", strconv.Itoa(len(tb)))
	_, _ = w.Write(tb)
	return true
}

func resizeMaxEdge(src image.Image, maxSide int) image.Image {
	b := src.Bounds()
	w, h := b.Dx(), b.Dy()
	if w <= 0 || h <= 0 || (w <= maxSide && h <= maxSide) {
		return src
	}
	var nw, nh int
	if w >= h {
		nw = maxSide
		nh = max(1, (h*maxSide)/w)
	} else {
		nh = maxSide
		nw = max(1, (w*maxSide)/h)
	}
	dst := image.NewRGBA(image.Rect(0, 0, nw, nh))
	for y := 0; y < nh; y++ {
		sy := b.Min.Y + (y*h)/nh
		for x := 0; x < nw; x++ {
			sx := b.Min.X + (x*w)/nw
			dst.Set(x, y, src.At(sx, sy))
		}
	}
	return dst
}

func applyOrientation(src image.Image, orientation uint32) image.Image {
	if orientation <= 1 || orientation > 8 {
		return src
	}
	b := src.Bounds()
	w, h := b.Dx(), b.Dy()
	switch orientation {
	case 3:
		dst := image.NewRGBA(image.Rect(0, 0, w, h))
		for y := 0; y < h; y++ {
			for x := 0; x < w; x++ {
				dst.Set(w-1-x, h-1-y, src.At(b.Min.X+x, b.Min.Y+y))
			}
		}
		return dst
	case 6:
		dst := image.NewRGBA(image.Rect(0, 0, h, w))
		for y := 0; y < h; y++ {
			for x := 0; x < w; x++ {
				dst.Set(h-1-y, x, src.At(b.Min.X+x, b.Min.Y+y))
			}
		}
		return dst
	case 8:
		dst := image.NewRGBA(image.Rect(0, 0, h, w))
		for y := 0; y < h; y++ {
			for x := 0; x < w; x++ {
				dst.Set(y, w-1-x, src.At(b.Min.X+x, b.Min.Y+y))
			}
		}
		return dst
	case 2:
		dst := image.NewRGBA(image.Rect(0, 0, w, h))
		for y := 0; y < h; y++ {
			for x := 0; x < w; x++ {
				dst.Set(w-1-x, y, src.At(b.Min.X+x, b.Min.Y+y))
			}
		}
		return dst
	default:
		dst := image.NewRGBA(image.Rect(0, 0, w, h))
		draw.Draw(dst, dst.Bounds(), src, b.Min, draw.Src)
		return dst
	}
}

var (
	metadataProbeMu   sync.Mutex
	metadataProbedIDs = make(map[int64]bool)
)

func enrichCommitRequestFromStorage(ctx context.Context, svc *migrator.Service, req *album.CommitRequest) {
	if req.Location == "" && req.Latitude != nil && req.Longitude != nil {
		req.Location = lookupOfflineCityLocation(*req.Latitude, *req.Longitude)
	}
	if svc == nil || req.PrimaryObjectHash == "" {
		return
	}
	needGeo := req.Latitude == nil || req.Longitude == nil || req.Location == ""
	needDims := req.Width == 0 || req.Height == 0
	needTime := req.CapturedAt == nil || req.CapturedAt.IsZero()
	needFmt := req.Format == "" || req.MimeType == ""
	if !needGeo && !needDims && !needTime && !needFmt {
		return
	}

	ownerNS := album.UserNamespace(req.OwnerID)
	raw, ok := readHeaderBytes(ctx, svc, ownerNS, req.PrimaryObjectHash, 512*1024)
	if !ok {
		return
	}
	parsed := extractMetadataFromBytes(raw, req.OriginalFilename, string(req.MediaType))
	// Non-faststart MP4/MOV puts 'moov' atom (mvhd/tkhd/©xyz) at the end of the file.
	if isISOBMFF(raw) && parsed.Latitude == nil && parsed.CapturedAt == nil {
		if meta, ok := svc.GetObjectMetaInNamespace(ownerNS, req.PrimaryObjectHash); ok && meta.SizeBytes > 512*1024 {
			tailStart := meta.SizeBytes - 512*1024
			if rc, _, err := svc.GetObjectRangeInNamespace(ctx, ownerNS, migrator.ObjectFolderOriginals, req.PrimaryObjectHash, "", &driver.ByteRange{Offset: tailStart, Length: 512 * 1024}); err == nil {
				tailBuf, _ := io.ReadAll(io.LimitReader(rc, 512*1024))
				_ = rc.Close()
				if len(tailBuf) > 16 {
					tailParsed := extractMetadataFromBytes(tailBuf, req.OriginalFilename, "video")
					if parsed.CapturedAt == nil {
						parsed.CapturedAt = tailParsed.CapturedAt
					}
					if parsed.Width == 0 && tailParsed.Width > 0 {
						parsed.Width, parsed.Height = tailParsed.Width, tailParsed.Height
					}
					if parsed.DurationMs == 0 {
						parsed.DurationMs = tailParsed.DurationMs
					}
					if parsed.Latitude == nil && tailParsed.Latitude != nil {
						parsed.Latitude, parsed.Longitude = tailParsed.Latitude, tailParsed.Longitude
						parsed.Location = tailParsed.Location
					}
				}
			}
		}
	}
	if req.CapturedAt == nil && parsed.CapturedAt != nil {
		req.CapturedAt = parsed.CapturedAt
	}
	if (req.Width == 0 || req.Height == 0) && parsed.Width > 0 && parsed.Height > 0 {
		req.Width, req.Height = parsed.Width, parsed.Height
	}
	if req.DurationMs == 0 && parsed.DurationMs > 0 {
		req.DurationMs = parsed.DurationMs
	}
	if req.Format == "" && parsed.Format != "" {
		req.Format = parsed.Format
	}
	if req.MimeType == "" && parsed.MimeType != "" {
		req.MimeType = parsed.MimeType
	}
	if (req.Latitude == nil || req.Longitude == nil) && parsed.Latitude != nil && parsed.Longitude != nil {
		req.Latitude = parsed.Latitude
		req.Longitude = parsed.Longitude
	}
	if req.Location == "" {
		if parsed.Location != "" {
			req.Location = parsed.Location
		} else if req.Latitude != nil && req.Longitude != nil {
			req.Location = lookupOfflineCityLocation(*req.Latitude, *req.Longitude)
		}
	}
	if (req.ExifJSON == "" || req.ExifJSON == "{}") && parsed.ExifJSON != "" {
		req.ExifJSON = parsed.ExifJSON
	}
}

func readHeaderBytes(ctx context.Context, svc *migrator.Service, namespace, hash string, maxBytes int64) ([]byte, bool) {
	meta, ok := svc.GetObjectMetaInNamespace(namespace, hash)
	if !ok || meta.SizeBytes <= 0 {
		return nil, false
	}
	limit := min(meta.SizeBytes, maxBytes)
	rc, _, err := svc.GetObjectRangeInNamespace(ctx, namespace, migrator.ObjectFolderOriginals, hash, "", &driver.ByteRange{Offset: 0, Length: limit})
	if err != nil {
		return nil, false
	}
	defer rc.Close()
	buf, err := io.ReadAll(io.LimitReader(rc, limit))
	if err != nil || len(buf) == 0 {
		return nil, false
	}
	return buf, true
}

func backfillAssetFromStorageIfNeeded(ctx context.Context, svc *migrator.Service, appSvc *album.Service, a *album.MediaAsset, storageReadBudget *int) {
	if svc == nil || appSvc == nil || a == nil {
		return
	}
	if a.Location != "" && a.Latitude != nil && a.Longitude != nil && a.Width > 0 {
		return
	}
	// If coordinates exist already but readable city location wasn't resolved yet:
	if a.Latitude != nil && a.Longitude != nil && strings.TrimSpace(a.Location) == "" {
		loc := lookupOfflineCityLocation(*a.Latitude, *a.Longitude)
		if loc != "" {
			if updated, ch := appSvc.BackfillAssetMetadata(a.ID, album.CommitRequest{Location: loc}); ch && updated != nil {
				*a = *updated
			}
		}
	}
	if a.Latitude != nil && a.Longitude != nil && a.Location != "" && a.Width > 0 {
		return
	}
	metadataProbeMu.Lock()
	already := metadataProbedIDs[a.ID]
	if !already && storageReadBudget != nil {
		if *storageReadBudget <= 0 {
			metadataProbeMu.Unlock()
			return
		}
		*storageReadBudget--
	}
	metadataProbedIDs[a.ID] = true
	metadataProbeMu.Unlock()
	if already && storageReadBudget != nil {
		return
	}

	if a.PrimaryObjectHash == "" {
		return
	}
	patch := album.CommitRequest{
		OwnerID:           a.OwnerID,
		OriginalFilename:  a.OriginalFilename,
		MediaType:         a.MediaType,
		PrimaryObjectHash: a.PrimaryObjectHash,
		Format:            a.Format,
		MimeType:          a.MimeType,
		Width:             a.Width,
		Height:            a.Height,
		DurationMs:        a.DurationMs,
		Location:          a.Location,
		Latitude:          a.Latitude,
		Longitude:         a.Longitude,
		ExifJSON:          a.ExifJSON,
		CapturedAt:        a.CapturedAt,
	}
	enrichCommitRequestFromStorage(ctx, svc, &patch)
	if updated, ch := appSvc.BackfillAssetMetadata(a.ID, patch); ch && updated != nil {
		*a = *updated
	}
}
