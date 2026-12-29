// `mln-bench-snapshot <id>`: builds the benchmarks' fixture snapshot from
// pinned public map data, stages it in `target/bench-fixtures-upload/<id>/` as
// it will sit under the manifest's base URL, and writes the manifest,
// `upstream/tools/bench/fixtures.json` (upstream/tools/bench/README.md).
//
// Downloads go through curl, at most 8 at once, and are kept in
// `target/bench-snapshot/downloads`, so building again fetches only what is
// missing; delete that directory to fetch everything anew.
//
// The program runs once: what it makes comes from `context.allocator` and goes
// when the process exits. Only what a library made with a destructor, and a
// tile's or an archive's bytes that the rest of the run doesn't need, are freed
// earlier.
package mln_tools_bench_snapshot

import "base:runtime"

import "core:c/libc"
import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:thread"

import "mln:support"
import mlt_core "mln:third_party/mlt_core"
import pmtiles "mln:third_party/pmtiles"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// The OpenFreeMap planet build the tiles come from. The TileJSON at
// `https://tiles.openfreemap.org/planet` names the build it serves now by a
// dated path; to snapshot a newer build, put that path here.
@(private = "file")
PLANET :: "https://tiles.openfreemap.org/planet/20261115_080022_pt"
// OpenFreeMap's Liberty style, as it serves it now.
@(private = "file")
STYLE :: "https://tiles.openfreemap.org/styles/liberty"
// OpenFreeMap's glyph server, which the style names.
@(private = "file")
GLYPHS :: "https://tiles.openfreemap.org/fonts"
// Mapterhorn's terrain tiles, which it builds from the best open elevation
// data of each area: USGS 3DEP around San Francisco, and Copernicus GLO-30 at
// low zooms. Mapterhorn serves only its latest build, so the snapshot holds
// the tiles as they were when it was built.
@(private = "file")
TERRAIN_TILES :: "https://tiles.mapterhorn.com"
// Where the snapshots are published, each under its id.
@(private = "file")
BASE_URL :: "https://mlc-data.sargunv.dev/benchmark-fixtures/"

// A file the snapshot holds as its source publishes it, at `path`.
@(private = "file")
Copied :: struct {
	path: string,
	url:  string,
}

// Natural Earth's countries at 1:10m, from release v5.1.2: the GeoJSON
// scenarios' data.
@(private = "file")
GEOJSON :: Copied {
	path = "geojson/ne_10m_admin_0_countries.geojson",
	url  = "https://raw.githubusercontent.com/nvkelso/natural-earth-vector/f1890d9f152c896d250a77557a5751a93d494776/geojson/ne_10m_admin_0_countries.geojson",
}

// The earthquakes of October 2026, as the USGS's event service lists them,
// oldest first: the data visualization scenarios' points. The service may
// revise an event later, so the snapshot holds the list as it was when it
// was built.
@(private = "file")
EARTHQUAKES :: Copied {
	path = "geojson/earthquakes-2026-10.geojson",
	url  = "https://earthquake.usgs.gov/fdsnws/event/1/query?format=geojson&starttime=2026-10-01&endtime=2026-11-01&orderby=time-asc",
}

// Font files, for the text scenarios that shape and rasterize glyphs from a
// font rather than read them from glyph ranges, with their licenses.
@(private = "file")
FONTS :: [4]Copied {
	{
		path = "fonts/NotoSans-Regular.ttf",
		url = "https://raw.githubusercontent.com/notofonts/notofonts.github.io/28b15b4b43b7bed62b5cf6e6b0b5ff5846270535/fonts/NotoSans/hinted/ttf/NotoSans-Regular.ttf",
	},
	{
		path = "fonts/NotoSans-LICENSE.txt",
		url = "https://raw.githubusercontent.com/notofonts/notofonts.github.io/28b15b4b43b7bed62b5cf6e6b0b5ff5846270535/fonts/LICENSE",
	},
	{
		path = "fonts/NotoSansJP-Regular.otf",
		url = "https://raw.githubusercontent.com/notofonts/noto-cjk/523d033d6cb47f4a80c58a35753646f5c3608a78/Sans/SubsetOTF/JP/NotoSansJP-Regular.otf",
	},
	{
		path = "fonts/NotoSansJP-LICENSE.txt",
		url = "https://raw.githubusercontent.com/notofonts/noto-cjk/523d033d6cb47f4a80c58a35753646f5c3608a78/LICENSE",
	},
}

// The licenses of the style, its icons and its fonts.
@(private = "file")
STYLE_LICENSE :: Copied {
	path = "styles/LICENSE.md",
	url  = "https://raw.githubusercontent.com/hyperknot/openfreemap-styles/006ea5796803ba2df4330888836cb0a8f17473b4/LICENSE.md",
}

// Glyph ranges a map can ask for whatever the labels' own characters:
// Arabic presentation forms, which shaping Arabic text gives, and the
// vertical forms of CJK punctuation. These, and the ranges of surrogates,
// are kept if the glyph server has them; every other range the labels need
// must be there.
@(private = "file")
SHAPING_RANGES :: [4]u32{0xFB00, 0xFC00, 0xFD00, 0xFE00}

// Builds the snapshot named by the one argument; exits with status 1 on a usage
// error or a failed build.
main :: proc() {
	context.allocator = support.process_allocator()
	args := os.args[1:]
	if len(args) != 1 {
		fmt.eprintln("usage: mln-bench-snapshot <snapshot id>")
		os.exit(1)
	}
	if error, failed := build(args[0]).?; failed {
		fmt.eprintfln("mln-bench-snapshot: %s", error)
		os.exit(1)
	}
}

// The repository's root, seen from this file's directory. `#directory` ends in
// a slash.
@(private = "file")
ROOT :: #directory + "../.."

// A tile set and its tiles.
@(private = "file")
Build_Set :: struct {
	set:   Tile_Set,
	tiles: [dynamic]Tile_Entry,
}

// A glyph range: its path in the snapshot, its first character and its
// download.
@(private = "file")
Build_Glyph :: struct {
	path:     string,
	first:    u32,
	download: Download,
}

// A path in the snapshot and the download that goes there.
@(private = "file")
Build_Copy :: struct {
	path:     string,
	download: Download,
}

// A path in the snapshot and the path of the file to copy there.
@(private = "file")
Build_File :: struct {
	path:   string,
	source: string,
}

// The error text lives in temp memory.
@(private = "file")
build :: proc(id: string) -> Maybe(string) {
	valid := id != ""
	for i in 0 ..< len(id) {
		switch id[i] {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_', '.':
		case:
			valid = false
		}
	}
	if !valid {
		b := strings.builder_make(context.temp_allocator)
		support.write_rust_debug_str(&b, id)
		strings.write_string(&b, " isn't a snapshot id: use letters, digits, '-', '_' and '.'")
		return strings.to_string(b)
	}
	root_path := posix.realpath(ROOT)
	if root_path == nil {
		return common.path_error(ROOT, os.Platform_Error(posix.errno()))
	}
	defer libc.free(rawptr(root_path))
	root := string(root_path)
	downloads := support.path_join(root, "target/bench-snapshot/downloads")
	uploads := support.path_join(root, "target/bench-fixtures-upload")
	staged := support.path_join(uploads, id)
	if os.exists(staged) {
		return fmt.tprintf("%s exists; a snapshot never changes, so give this one another id", staged)
	}
	common.path_error(uploads, common.make_directories(uploads)) or_return
	// Built beside its place and renamed into it once complete.
	out, out_err := os.make_directory_temp(uploads, fmt.tprintf(".%s-*", id), context.allocator)
	if out_err != nil {
		return common.path_error(uploads, out_err)
	}
	kept := false
	defer if !kept {
		_ = os.remove_all(out)
	}

	// The planet's description and the style.
	planet := download_make(downloads, PLANET)
	liberty_download := download_make(downloads, STYLE)
	fetch_all({&planet, &liberty_download}) or_return
	tilejson := read_json(planet.path) or_return
	liberty := read_json(liberty_download.path) or_return
	tile_url :: PLANET + "/{z}/{x}/{y}.pbf"
	tiles_url := serde_json.value_index_array(serde_json.value_index(tilejson, "tiles"), 0)
	if !serde_json.value_equal(tiles_url, tile_url) {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, PLANET + " names tiles ")
		serde_json.value_format(&b, tiles_url)
		strings.write_string(&b, ", not " + tile_url)
		return strings.to_string(b)
	}
	sprite_url, has_sprite := serde_json.value_as_str(serde_json.value_index(liberty, "sprite"))
	if !has_sprite {
		return "the style has no sprite"
	}
	SPRITE_ORIGIN :: "https://tiles.openfreemap.org/"
	if !strings.has_prefix(sprite_url, SPRITE_ORIGIN) {
		return "the sprite isn't OpenFreeMap's"
	}
	sprite_path := sprite_url[len(SPRITE_ORIGIN):]
	stacks := font_stacks(&liberty) or_return
	label_property_names := label_properties(&liberty)
	source_layer_names := source_layers(&liberty)

	// The tiles, checked against what the style reads.
	sets := make([dynamic]Build_Set)
	for set in ([]Tile_Set{STREET, WORLD, CJK}) {
		tiles := fetch_tiles(downloads, set) or_return
		append(&sets, Build_Set{set, tiles})
		check_tiles(set, tiles[:], source_layer_names) or_return
	}

	// Every glyph range that the labels' characters fall in, for every font, by
	// the upper byte of the range's first character.
	ranges: [256]bool
	ranges[0] = true
	shaping_ranges := SHAPING_RANGES
	for start in shaping_ranges {
		ranges[start >> 8] = true
	}
	cjk_labels := 0
	for &set in sets {
		for entry in set.tiles {
			texts := label_texts(entry.data, label_property_names) or_return
			for text in texts {
				has_cjk := false
				// A map asks for the glyph range of each character a glyph
				// PBF can hold, which are those in the BMP.
				for c in text {
					has_cjk ||= is_cjk(c)
					if c <= 0xFFFF {
						ranges[c >> 8] = true
					}
					// The padding falls in range 0, which is always there.
					for upper in support.rune_to_uppercase(c) {
						if upper <= 0xFFFF {
							ranges[upper >> 8] = true
						}
					}
				}
				if set.set.name == CJK.name && has_cjk {
					cjk_labels += 1
				}
			}
		}
	}
	if cjk_labels == 0 {
		return "the cjk tiles have no label in Japanese script"
	}
	fmt.eprintfln("mln-bench-snapshot: %d label strings of the cjk tiles are in CJK script", cjk_labels)
	glyphs := make([dynamic]Build_Glyph)
	for stack in stacks {
		segment := encode_segment(stack)
		for needed, i in ranges {
			if !needed {
				continue
			}
			start := u32(i) << 8
			path := fmt.aprintf("glyphs/%s/%d-%d.pbf", stack, start, start + 255)
			url := fmt.aprintf("%s/%s/%d-%d.pbf", GLYPHS, segment, start, start + 255)
			append(&glyphs, Build_Glyph{path, start, download_make(downloads, url)})
		}
	}
	glyph_downloads := make([]^Download, len(glyphs))
	for &glyph, i in glyphs {
		glyph_downloads[i] = &glyph.download
	}
	found := fetch(glyph_downloads) or_return
	files := make([dynamic]Build_File)
	absent := make([dynamic]string)
	for &glyph, i in glyphs {
		path, start := glyph.path, glyph.first
		switch found[i] {
		case .Body:
			append(&files, Build_File{path, glyph.download.path})
		case .Missing:
			if slice.contains(shaping_ranges[:], start) || start >= 0xD800 && start < 0xE000 {
				fmt.eprintfln("mln-bench-snapshot: the glyph server has no %s, which a map then lacks too", path)
			} else {
				append(&absent, path)
			}
		}
	}
	if len(absent) > 0 {
		return fmt.tprintf(
			"the glyph server lacks ranges the labels need:\n  %s",
			strings.join(absent[:], "\n  ", context.temp_allocator),
		)
	}
	fmt.eprintfln("mln-bench-snapshot: %d glyph ranges for %d font stacks", len(files), len(stacks))

	// The sprite, the font files, the GeoJSON and the licenses.
	copies := make([dynamic]Build_Copy)
	for suffix in ([]string{".json", ".png", "@2x.json", "@2x.png"}) {
		path := strings.concatenate({sprite_path, suffix})
		url := strings.concatenate({sprite_url, suffix})
		append(&copies, Build_Copy{path, download_make(downloads, url)})
	}
	fonts := FONTS
	for list in ([][]Copied{fonts[:], {GEOJSON, EARTHQUAKES, STYLE_LICENSE}}) {
		for copied in list {
			append(&copies, Build_Copy{copied.path, download_make(downloads, copied.url)})
		}
	}
	copy_downloads := make([]^Download, len(copies))
	for &copied, i in copies {
		copy_downloads[i] = &copied.download
	}
	fetch_all(copy_downloads) or_return
	for &copied in copies {
		append(&files, Build_File{copied.path, copied.download.path})
	}
	for file in files {
		target := support.path_join(out, file.path)
		common.make_parent_directory(target) or_return
		common.path_error(target, os.copy_file(target, file.source)) or_return
	}
	earthquakes := support.path_join(out, EARTHQUAKES.path)
	with_depths(earthquakes) or_return

	// The archives, and the street tiles again as MLT.
	tile_sets := serde_json.object_make()
	for &set in sets {
		path := fmt.aprintf("tiles/%s.pmtiles", set.set.name)
		write_archive(out, path, set.set, .Mvt, set.tiles[:], &tilejson) or_return
		object_set(&tile_sets, set.set.name, tile_set_entry(set.set, path, .Mvt, set.tiles[:]))
	}
	flight := make([dynamic]Tile_Entry)
	for &set in sets {
		append(&flight, ..set.tiles[:])
	}
	// Of the tiles several sets have, the last: the sort is stable.
	tile_entries_sort(flight[:])
	unique := 0
	for entry, i in flight {
		if i + 1 == len(flight) || flight[i + 1].id != entry.id {
			flight[unique] = entry
			unique += 1
		}
	}
	resize(&flight, unique)
	flight_path := "tiles/" + FLIGHT.name + ".pmtiles"
	write_archive(out, flight_path, FLIGHT, .Mvt, flight[:], &tilejson) or_return
	object_set(&tile_sets, FLIGHT.name, tile_set_entry(FLIGHT, flight_path, .Mvt, flight[:]))
	street := sets[0].tiles[:]
	fmt.eprintfln("mln-bench-snapshot: encoding %d street tiles as MLT", len(street))
	mlt := encode_all(street) or_return
	// `mlt` has `street`'s ids, in its order.
	for entry, i in mlt {
		mvt := mvt_layers(street[i].data) or_return
		layers := mlt_layers(entry.data) or_return
		if !slice.equal(layers, mvt) {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "MLT tile ")
			tile_coord_debug_format(&b, entry.id)
			strings.write_string(&b, " has layers ")
			strings_debug_format(&b, layers, "{", "}")
			strings.write_string(&b, ", its MVT tile ")
			strings_debug_format(&b, mvt, "{", "}")
			return strings.to_string(b)
		}
	}
	mlt_path :: "tiles/street-mlt.pmtiles"
	write_archive(out, mlt_path, STREET, .Mlt, mlt, &tilejson) or_return
	object_set(&tile_sets, "street-mlt", tile_set_entry(STREET, mlt_path, .Mlt, mlt))

	// The terrain.
	terrain := fetch_terrain(downloads) or_return
	terrain_path := "tiles/" + TERRAIN.name + ".pmtiles"
	terrain_file := support.path_join(out, terrain_path)
	common.make_parent_directory(terrain_file) or_return
	terrain_metadata := serde_json.json_object(
		{"name", TERRAIN.name},
		{"description", TERRAIN.description},
		{"attribution", "<a href='https://mapterhorn.com/attribution'>© Mapterhorn</a>"},
		{"encoding", "terrarium"},
	)
	tiles_write_archive(terrain_file, TERRAIN, .Webp, terrain[:], &terrain_metadata) or_return
	check_archive(terrain_file, terrain[:]) or_return
	object_set(&tile_sets, TERRAIN.name, tile_set_entry(TERRAIN, terrain_path, .Webp, terrain[:]))

	// The style.
	style_changes := localize(&liberty, sprite_path) or_return
	style_file := support.path_join(out, "styles/liberty.json")
	common.make_parent_directory(style_file) or_return
	write_json(style_file, liberty) or_return

	// The manifest, and the snapshot in its place.
	snapshot_files := list_files(out) or_return
	file_count := len(snapshot_files)
	total: u64
	for file in snapshot_files {
		size, _ := serde_json.value_as_u64(serde_json.value_index(file, "size"))
		total += size
	}
	style_change_values := make(serde_json.Array, 0, len(style_changes))
	for change in style_changes {
		append(&style_change_values, change)
	}
	manifest := serde_json.json_object(
		{"snapshot", id},
		{"base_url", fmt.tprintf("%s%s/", BASE_URL, id)},
		{
			"description",
			"The benchmarks' map data: OpenFreeMap's OpenMapTiles vector tiles of central San " +
			"Francisco (street, and street-mlt as MLT), of the whole world to zoom 4 (world), of central " +
			"Tokyo (cjk) and of all three in one (flight), and Mapterhorn's terrain tiles of central San Francisco (terrain), each a PMTiles " +
			"archive; OpenFreeMap's Liberty style pointed at them, with its sprite and the glyph ranges the " +
			"tiles' labels need; Noto Sans font files; and as GeoJSON, Natural Earth's countries and the USGS's " +
			"earthquakes of October 2026. tools/bench-snapshot built it.",
		},
		{"attribution", "OpenFreeMap © OpenMapTiles Data from OpenStreetMap"},
		{"sources", sources(sprite_url)},
		{"style_changes", style_change_values},
		{"tile_sets", tile_sets},
		{"files", serde_json.Array(snapshot_files)},
	)
	kept = true
	common.path_error(staged, os.rename(out, staged)) or_return
	manifest_path := support.path_join(root, "upstream/tools/bench/fixtures.json")
	write_json(manifest_path, manifest) or_return
	fmt.printfln("staged %s (%d files, %.1f MB)", staged, file_count, f64(total) / 1e6)
	fmt.printfln("wrote %s", manifest_path)
	return nil
}

// A download of `url` into the download directory, at a path that
// mirrors the URL's.
@(private)
download_make :: proc(downloads: string, url: string) -> Download {
	relative := url
	if i := strings.index(url, "://"); i >= 0 {
		relative = url[i + len("://"):]
	}
	b := strings.builder_make()
	strings.write_string(&b, downloads)
	for segment in strings.split(relative, "/") {
		if segment != "" && segment != ".." {
			strings.write_byte(&b, '/')
			strings.write_string(&b, segment)
		}
	}
	// A URL that names a directory, such as the planet's TileJSON, which
	// its tiles' URLs continue.
	strings.write_string(&b, "/@")
	return Download{url = url, path = strings.to_string(b)}
}

// Fetches every download, each of which must be found. The error text lives
// in temp memory.
@(private)
fetch_all :: proc(downloads: []^Download) -> Maybe(string) {
	found := fetch(downloads) or_return
	missing := make([dynamic]string)
	for download, i in downloads {
		if found[i] == .Missing {
			append(&missing, download.url)
		}
	}
	if len(missing) == 0 {
		return nil
	}
	return fmt.tprintf("not found:\n  %s", strings.join(missing[:], "\n  ", context.temp_allocator))
}

// The error text lives in temp memory.
@(private = "file")
read_json :: proc(path_: string) -> (value: serde_json.Value, err: Maybe(string)) {
	text, read_err := os.read_entire_file(path_, context.allocator)
	if read_err != nil {
		return nil, common.path_error(path_, read_err)
	}
	parsed, parse_err := serde_json.from_slice(text)
	if parse_err != nil {
		return nil, fmt.tprintf("%s: %s", path_, serde_json.error_text(parse_err))
	}
	return parsed, nil
}

// Writes `value` as pretty JSON and a line's end. The error text lives in temp
// memory.
@(private = "file")
write_json :: proc(path_: string, value: serde_json.Value) -> Maybe(string) {
	b := strings.builder_make()
	serde_json.write_pretty(&b, value)
	strings.write_byte(&b, '\n')
	return common.path_error(path_, os.write_entire_file(path_, strings.to_string(b)))
}

// Copies each earthquake's depth, the third coordinate of its point, into
// its `depth` property, which a style's expressions can read, as an
// application that colours earthquakes by depth does.
//
// The error text lives in temp memory.
@(private)
with_depths :: proc(path_: string) -> Maybe(string) {
	collection := read_json(path_) or_return
	features := member_of(&collection, "features", serde_json.Array)
	if features == nil {
		return "the earthquakes aren't a feature collection"
	}
	for &feature in features {
		coordinates := serde_json.value_index(serde_json.value_index(feature, "geometry"), "coordinates")
		depth := serde_json.value_index_array(coordinates, 2)
		if !serde_json.value_is_number(depth) {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "an earthquake without a depth: ")
			serde_json.value_format(&b, serde_json.value_index(feature, "id"))
			return strings.to_string(b)
		}
		// Null, or no properties, becomes an object.
		properties := serde_json.object_entry_or_insert(&feature.(serde_json.Object), strings.clone("properties"), nil)
		if properties^ == nil {
			properties^ = serde_json.object_make()
		}
		object, ok := &properties.(serde_json.Object)
		if !ok {
			return "cannot access key \"depth\" in an earthquake's properties"
		}
		object_set(object, "depth", depth)
	}
	text := serde_json.to_string(collection)
	return common.path_error(path_, os.write_entire_file(path_, text))
}

// How many of `tiles` each zoom has.
@(private = "file")
tiles_by_zoom :: proc(tiles: []Tile_Entry) -> [pmtiles.MAX_ZOOM + 1]int {
	by_zoom: [pmtiles.MAX_ZOOM + 1]int
	for entry in tiles {
		by_zoom[pmtiles.tile_coord_from_tile_id(entry.id).z] += 1
	}
	return by_zoom
}

// Writes `list` between `open` and `close`, each string quoted and escaped:
// `["a", "b"]`.
@(private = "file")
strings_debug_format :: proc(b: ^strings.Builder, list: []string, open, close: string) {
	strings.write_string(b, open)
	for s, i in list {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		support.write_rust_debug_str(b, s)
	}
	strings.write_string(b, close)
}

// The terrain tiles over `TERRAIN`'s area, sorted by id. A tile Mapterhorn
// lacks, as over the sea, is left out; each zoom must have some.
//
// The error text lives in temp memory.
@(private)
fetch_terrain :: proc(downloads: string) -> (tiles: [dynamic]Tile_Entry, err: Maybe(string)) {
	coords := tile_set_tiles(TERRAIN)
	fetches := make([dynamic]Download, 0, len(coords))
	for coord in coords {
		z, x, y := coord.z, coord.x, coord.y
		url := fmt.aprintf("%s/%d/%d/%d.webp", TERRAIN_TILES, z, x, y)
		append(&fetches, download_make(downloads, url))
	}
	fmt.eprintfln("mln-bench-snapshot: %d tiles for %s", len(coords), TERRAIN.name)
	pointers := make([]^Download, len(fetches))
	for &download, i in fetches {
		pointers[i] = &download
	}
	found := fetch(pointers) or_return
	entries := make([dynamic]Tile_Entry)
	for coord, i in coords {
		if found[i] == .Missing {
			continue
		}
		data, read_err := os.read_entire_file(fetches[i].path, context.allocator)
		if read_err != nil {
			return nil, common.path_error(fetches[i].path, read_err)
		}
		if !strings.has_prefix(string(data), "RIFF") {
			return nil, fmt.tprintf("%s isn't a WebP image", fetches[i].url)
		}
		append(&entries, Tile_Entry{pmtiles.tile_id_from_tile_coord(coord), data})
	}
	tile_entries_sort(entries[:])
	by_zoom := tiles_by_zoom(entries[:])
	for z in 0 ..= TERRAIN.max_zoom {
		if by_zoom[z] == 0 {
			return nil, fmt.tprintf("%s has no tile at zoom %d", TERRAIN.name, z)
		}
	}
	return entries, nil
}

// The tiles of `set`, uncompressed, by id. The planet has every tile, so a
// missing one fails; an empty one, which the planet may answer with no
// content, is left out of the archive as PMTiles requires.
//
// The error text lives in temp memory.
@(private)
fetch_tiles :: proc(downloads: string, set: Tile_Set) -> (tiles: [dynamic]Tile_Entry, err: Maybe(string)) {
	coords := tile_set_tiles(set)
	fetches := make([dynamic]Download, 0, len(coords))
	for coord in coords {
		z, x, y := coord.z, coord.x, coord.y
		url := fmt.aprintf("%s/%d/%d/%d.pbf", PLANET, z, x, y)
		append(&fetches, download_make(downloads, url))
	}
	fmt.eprintfln("mln-bench-snapshot: %d tiles for %s", len(coords), set.name)
	pointers := make([]^Download, len(fetches))
	for &download, i in fetches {
		pointers[i] = &download
	}
	fetch_all(pointers) or_return
	entries := make([dynamic]Tile_Entry)
	for coord, i in coords {
		data, read_err := os.read_entire_file(fetches[i].path, context.allocator)
		if read_err != nil {
			return nil, common.path_error(fetches[i].path, read_err)
		}
		if len(data) == 0 {
			continue
		}
		append(&entries, Tile_Entry{pmtiles.tile_id_from_tile_coord(coord), data})
	}
	tile_entries_sort(entries[:])
	return entries, nil
}

// Checks that `set` has tiles at each of its zooms, and that its tiles hold
// every layer the style draws, at least one tile each. `tiles` is sorted by
// id and `source_layers` by name. The error text lives in temp memory.
@(private)
check_tiles :: proc(set: Tile_Set, tiles: []Tile_Entry, source_layers: []string) -> Maybe(string) {
	by_zoom := tiles_by_zoom(tiles)
	layers := make([dynamic]string)
	for entry in tiles {
		tile_layer_names := mvt_layers(entry.data) or_return
		for name in tile_layer_names {
			string_set_insert(&layers, name)
		}
	}
	expected := tile_set_tiles(set)
	for z in 0 ..= set.max_zoom {
		count := 0
		for coord in expected {
			if coord.z == z {
				count += 1
			}
		}
		found := by_zoom[z]
		fmt.eprintfln("mln-bench-snapshot: %s zoom %d: %d of %d tiles have data", set.name, z, found, count)
		if found == 0 {
			return fmt.tprintf("%s has no tile at zoom %d", set.name, z)
		}
	}
	missing := make([dynamic]string)
	for name in source_layers {
		if _, has_layer := slice.binary_search(layers[:], name); !has_layer {
			append(&missing, name)
		}
	}
	b := strings.builder_make(context.temp_allocator)
	strings_debug_format(&b, missing[:], "[", "]")
	fmt.eprintfln("mln-bench-snapshot: %s lacks the style's layers %s", set.name, strings.to_string(b))
	if set.name != WORLD.name && len(missing) > 0 {
		return fmt.tprintf("%s's tiles lack the style's layers %s", set.name, strings.to_string(b))
	}
	return nil
}

// The strings of the properties that labels read, in every feature of a
// tile. `properties` is sorted.
//
// The error text lives in temp memory.
@(private)
label_texts :: proc(data: []u8, properties: []string) -> (texts: []string, err: Maybe(string)) {
	features, mvt_err := mlt_core.mvt_to_feature_collection(data)
	defer mlt_core.feature_collection_destroy(&features)
	mlt_error_to_string(mvt_err) or_return
	list := make([dynamic]string)
	for feature in features.features {
		for property in feature.properties {
			if _, reads := slice.binary_search(properties, property.key); !reads {
				continue
			}
			if text, ok := property.value.(string); ok {
				append(&list, strings.clone(text))
			}
		}
	}
	return list[:], nil
}

@(private)
is_cjk :: proc(character: rune) -> bool {
	switch character {
	case 0x3040 ..= 0x30FF, 0x3400 ..= 0x4DBF, 0x4E00 ..= 0x9FFF:
		return true
	}
	return false
}

// One of `encode_all`'s threads.
@(private = "file")
Encode_All_Worker :: struct {
	tiles:   []Tile_Entry, // Borrowed: valid until the thread is joined.
	encoded: [dynamic]Tile_Entry,
	err:     Maybe(string),
	thread:  ^thread.Thread,
}

@(private = "file")
encode_all_worker_run :: proc(worker: ^Encode_All_Worker) {
	defer runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
	defer support.run_thread_destructors()
	for entry in worker.tiles {
		mlt, err := encode_mlt(entry.data)
		if text, failed := err.?; failed {
			worker.err = strings.clone(text)
			return
		}
		append(&worker.encoded, Tile_Entry{entry.id, mlt[:]})
		runtime.free_all(context.temp_allocator)
	}
}

// Every tile as MLT, encoded on every core, sorted by id. Its threads are
// joined before it returns; they allocate from `context.allocator` too, which
// must allow that.
//
// The error text lives in temp memory.
@(private)
encode_all :: proc(tiles: []Tile_Entry) -> (encoded: []Tile_Entry, err: Maybe(string)) {
	threads := os.get_processor_core_count()
	if threads <= 0 {
		threads = 4
	}
	chunk := max((len(tiles) + threads - 1) / threads, 1)
	workers := make([]Encode_All_Worker, (len(tiles) + chunk - 1) / chunk)
	for &worker, i in workers {
		worker = Encode_All_Worker {
			tiles   = tiles[i * chunk:min((i + 1) * chunk, len(tiles))],
			encoded = make([dynamic]Tile_Entry),
		}
		worker.thread = thread.create_and_start_with_poly_data(
			&worker,
			encode_all_worker_run,
			support.thread_context(context.allocator),
		)
	}
	for &worker in workers {
		if worker.thread == nil {
			worker.err = "failed to spawn thread"
			continue
		}
		thread.join(worker.thread)
		thread.destroy(worker.thread)
	}
	list := make([dynamic]Tile_Entry, 0, len(tiles))
	for &worker in workers {
		if worker.err != nil {
			return nil, worker.err
		}
		append(&list, ..worker.encoded[:])
	}
	return list[:], nil
}

// Writes the archive at `path_` under `out`, and reads it back. The error text
// lives in temp memory.
@(private = "file")
write_archive :: proc(
	out: string,
	path_: string,
	set: Tile_Set,
	encoding: Encoding,
	tiles: []Tile_Entry,
	tilejson: ^serde_json.Value,
) -> Maybe(string) {
	file := support.path_join(out, path_)
	common.make_parent_directory(file) or_return
	archive_metadata := metadata(set, encoding, tilejson)
	tiles_write_archive(file, set, encoding, tiles, &archive_metadata) or_return
	return check_archive(file, tiles)
}

// The manifest's description of a tile set's archive.
@(private)
tile_set_entry :: proc(set: Tile_Set, path_: string, encoding: Encoding, tiles: []Tile_Entry) -> serde_json.Value {
	@(static, rodata)
	encoding_names := [Encoding]string {
		.Mvt  = "mvt",
		.Mlt  = "mlt",
		.Webp = "terrarium-webp",
	}
	area, bounds := set.area, tile_set_bounds(set)
	return serde_json.json_object(
		{"archive", path_},
		{"encoding", encoding_names[encoding]},
		{"description", set.description},
		{"area", serde_json.json_array(area[0], area[1], area[2], area[3])},
		{"bounds", serde_json.json_array(bounds[0], bounds[1], bounds[2], bounds[3])},
		{"zooms", serde_json.json_array(u64(0), u64(set.max_zoom))},
		{"tiles", u64(len(tiles))},
	)
}

// Every file under `dir`, by path relative to it with `/` between
// components, with its size and SHA-256, sorted by path.
//
// The error text lives in temp memory.
@(private)
list_files :: proc(dir: string) -> (files: [dynamic]serde_json.Value, err: Maybe(string)) {
	walk :: proc(dir: string, prefix: string, files: ^[dynamic]serde_json.Value) -> Maybe(string) {
		entries, read_err := os.read_all_directory_by_path(dir, context.allocator)
		if read_err != nil {
			return common.path_error(dir, read_err)
		}
		for entry in entries {
			if _, ok := support.utf8_validate(transmute([]u8)entry.name); !ok {
				return fmt.tprintf("%s isn't UTF-8", support.string_from_utf8_lossy(transmute([]u8)entry.name))
			}
			file := support.path_join(dir, entry.name)
			path := strings.concatenate({prefix, entry.name})
			if os.is_directory(file) {
				directory := strings.concatenate({path, "/"})
				walk(file, directory, files) or_return
				continue
			}
			data, file_err := os.read_entire_file(file, context.allocator)
			if file_err != nil {
				return common.path_error(path, file_err)
			}
			hash: sha2.Context_256
			sha2.init_256(&hash)
			sha2.update(&hash, data)
			digest: [sha2.DIGEST_SIZE_256]u8
			sha2.final(&hash, digest[:])
			sha256 := string(hex.encode(digest[:]))
			append(files, serde_json.json_object({"path", path}, {"size", u64(len(data))}, {"sha256", sha256}))
		}
		return nil
	}
	files = make([dynamic]serde_json.Value)
	walk(dir, "", &files) or_return
	slice.sort_by(files[:], proc(a, b: serde_json.Value) -> bool {
		a_path, _ := serde_json.value_as_str(serde_json.value_index(a, "path"))
		b_path, _ := serde_json.value_as_str(serde_json.value_index(b, "path"))
		return a_path < b_path
	})
	return files, nil
}

// Where the snapshot's data comes from, and under what terms.
@(private)
sources :: proc(sprite_url: string) -> serde_json.Value {
	return serde_json.json_array(
		serde_json.json_object(
			{
				"files",
				serde_json.json_array(
					"tiles/street.pmtiles",
					"tiles/street-mlt.pmtiles",
					"tiles/world.pmtiles",
					"tiles/cjk.pmtiles",
					"tiles/flight.pmtiles",
				),
			},
			{
				"origin",
				"OpenFreeMap's planet build " +
				PLANET +
				", in the OpenMapTiles schema; street-mlt holds the street tiles re-encoded as MLT",
			},
			{
				"license",
				"Map data © OpenStreetMap contributors, under the Open Database License 1.0 " +
				"(https://www.openstreetmap.org/copyright). OpenMapTiles' schema and design are under CC BY 4.0 " +
				"(https://github.com/openmaptiles/openmaptiles/blob/master/LICENSE.md).",
			},
			{"attribution", "OpenFreeMap © OpenMapTiles Data from OpenStreetMap"},
		),
		serde_json.json_object(
			{"files", serde_json.json_array("styles/liberty.json", "styles/LICENSE.md")},
			{"origin", "OpenFreeMap's Liberty style, " + STYLE + ", changed as style_changes says"},
			{
				"license",
				"MIT (OpenFreeMap styles), from OSM Liberty and OSM Bright: code under the BSD 3-Clause " +
				"License, design under CC BY 4.0; styles/LICENSE.md has the terms.",
			},
		),
		serde_json.json_object(
			{"files", serde_json.json_array("sprites/")},
			{"origin", fmt.tprintf("The style's sprite, %s", sprite_url)},
			{
				"license",
				"The Maki icons, CC0 1.0; the right arrow from Wikimedia Commons, public domain " +
				"(styles/LICENSE.md).",
			},
		),
		serde_json.json_object(
			{"files", serde_json.json_array("glyphs/")},
			{"origin", "OpenFreeMap's glyph ranges of Noto Sans, " + GLYPHS},
			{"license", "SIL Open Font License 1.1 (fonts/NotoSans-LICENSE.txt)."},
		),
		serde_json.json_object(
			{"files", serde_json.json_array("fonts/")},
			{"origin", "Noto Sans (notofonts/notofonts.github.io) and Noto Sans JP (notofonts/noto-cjk, Sans2.004)"},
			{"license", "SIL Open Font License 1.1 (fonts/NotoSans-LICENSE.txt, fonts/NotoSansJP-LICENSE.txt)."},
		),
		serde_json.json_object(
			{"files", serde_json.json_array(GEOJSON.path)},
			{"origin", "Natural Earth v5.1.2, Admin 0 – Countries at 1:10m (nvkelso/natural-earth-vector)"},
			{"license", "Public domain (https://www.naturalearthdata.com/about/terms-of-use/)."},
		),
		serde_json.json_object(
			{"files", serde_json.json_array("tiles/terrain.pmtiles")},
			{"origin", "Mapterhorn's terrain tiles, " + TERRAIN_TILES + ", as served when the snapshot was built"},
			{
				"license",
				"Around San Francisco, USGS 3DEP elevation models, public domain (U.S. Government Work); " +
				"at low zooms, Copernicus GLO-30 under the Copernicus full, free and open license: © DLR e.V. " +
				"2010-2014 and © Airbus Defence and Space GmbH 2014-2018, provided under COPERNICUS by the " +
				"European Union and ESA, all rights reserved. Mapterhorn lists its sources at " +
				"https://mapterhorn.com/attribution.",
			},
			{"attribution", "© Mapterhorn"},
		),
		serde_json.json_object(
			{"files", serde_json.json_array(EARTHQUAKES.path)},
			{
				"origin",
				"The USGS's earthquake catalog, " +
				EARTHQUAKES.url +
				", as served when the snapshot was built, with each event's depth " +
				"(its point's third coordinate) copied into its depth property",
			},
			{
				"license",
				"Public domain (U.S. Government Work, https://www.usgs.gov/information-policies-and-instructions/copyrights-and-credits).",
			},
			{"attribution", "U.S. Geological Survey"},
		),
	)
}
