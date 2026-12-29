#+test
#+private file
package mln_tools_bench_snapshot

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import pmtiles "mln:third_party/pmtiles"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

@(test)
tiles__tests__a_tile_set_covers_its_area_and_one_tile_more :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	x, y := tile(-122.42, 37.77, 14)
	testing.expect_value(t, [2]u32{x, y}, [2]u32{2620, 6333})
	tiles := tile_set_tiles(STREET)
	origin, origin_err := pmtiles.tile_coord_make(0, 0, 0)
	if !testing.expect_value(t, origin_err, nil) {
		return
	}
	testing.expect(t, slice.contains(tiles, origin))
	city, city_err := pmtiles.tile_coord_make(14, 2620, 6333)
	if !testing.expect_value(t, city_err, nil) {
		return
	}
	testing.expect(t, slice.contains(tiles, city))
	// Zoom 1 has 4 tiles; a set never leaves the world.
	world := tile_set_tiles(WORLD)
	testing.expect_value(t, len(world), 1 + 4 + 16 + 64 + 256)
	bounds := tile_set_bounds(STREET)
	west, south, east, north := bounds[0], bounds[1], bounds[2], bounds[3]
	testing.expect(
		t,
		west < STREET.area[0] && east > STREET.area[2] && south < STREET.area[1] && north > STREET.area[3],
	)
}

// Each encoding's archive reads back what it was given, and only that.
@(test)
port__tiles__an_archive_reads_back_its_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	dir := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	mvt, mvt_ok := testkit.read_crate_file(t, "", "testdata/test/fixtures/api/assets/streets/10-163-395.vector.pbf")
	if !mvt_ok {
		return
	}
	mlt, mlt_err := encode_mlt(mvt)
	testing.expect_value(t, mlt_err, nil)

	tilejson, json_err := serde_json.from_str(`{"attribution": "a", "vector_layers": [{"id": "water"}]}`)
	testing.expect(t, json_err == nil)
	texts := [Encoding]string {
		.Mvt  = "{\"name\":\"street\",",
		.Mlt  = "{\"name\":\"street-mlt\",",
		.Webp = "{\"name\":\"street\",",
	}
	for encoding in Encoding {
		tile := mlt[:] if encoding == .Mlt else mvt
		tiles := []Tile_Entry{{0, tile}, {1, tile[:10]}, {5, tile}}
		about := metadata(STREET, encoding, &tilejson)
		text := serde_json.to_string(about)
		testing.expect(t, strings.has_prefix(text, texts[encoding]))
		testing.expect(
			t,
			strings.has_suffix(text, `,"attribution":"a","version":null,"vector_layers":[{"id":"water"}]}`),
		)
		path := support.path_join(dir, "archive.pmtiles")
		testing.expect_value(t, tiles_write_archive(path, STREET, encoding, tiles, &about), nil)
		testing.expect_value(t, check_archive(path, tiles), nil)
		expect_street_header(t, path, encoding)
		tiles[1].data = tile[:9]
		testing.expect_value(
			t,
			check_archive(path, tiles),
			strings.concatenate({path, ": tile TileCoord { z: 1, x: 0, y: 0 } doesn't read back"}),
		)
		testing.expect(t, check_archive(path, {{2, tile}}) != nil)
	}
}

// The header is the oracle's for the street tiles.
expect_street_header :: proc(t: ^testing.T, path: string, encoding: Encoding) {
	reader, reader_err := pmtiles.pm_tiles_reader_make_with_path(path)
	defer pmtiles.pm_tiles_reader_destroy(&reader)
	if !testing.expect(t, reader_err == nil) {
		return
	}
	header := &reader.header
	types := [Encoding]pmtiles.Tile_Type {
		.Mvt  = .Mvt,
		.Mlt  = .Mlt,
		.Webp = .Webp,
	}
	testing.expect_value(t, header.tile_type, types[encoding])
	testing.expect_value(t, header.tile_compression, pmtiles.Compression.Gzip if encoding == .Mvt else .None)
	testing.expect_value(t, [3]u8{header.min_zoom, header.max_zoom, header.center_zoom}, [3]u8{0, 14, 12})
	testing.expect_value(
		t,
		[4]f64{header.min_longitude, header.min_latitude, header.max_longitude, header.max_latitude},
		[4]f64{-122.5415039, 37.6838203, -122.3217773, 37.8401568},
	)
	testing.expect_value(t, [2]f64{header.center_longitude, header.center_latitude}, [2]f64{-122.435, 37.76})
}

// A tile has the same layers as MLT as it has as MVT.
@(test)
port__tiles__an_mlt_tile_keeps_its_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	context.allocator = context.temp_allocator
	mvt, mvt_ok := testkit.read_crate_file(t, "", "testdata/test/fixtures/api/assets/streets/10-163-395.vector.pbf")
	if !mvt_ok {
		return
	}
	mlt, encode_err := encode_mlt(mvt)
	testing.expect_value(t, encode_err, nil)
	// What the oracle encodes.
	hash: sha2.Context_256
	sha2.init_256(&hash)
	sha2.update(&hash, mlt[:])
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&hash, digest[:])
	testing.expect_value(t, len(mlt), 122037)
	testing.expect_value(
		t,
		string(hex.encode(digest[:])),
		"8a077922428050744a2fbe9fd8f8d0827e1335adb6cb77278f11a42df38bded8",
	)
	expected, mvt_err := mvt_layers(mvt)
	testing.expect_value(t, mvt_err, nil)
	layers, mlt_err := mlt_layers(mlt[:])
	testing.expect_value(t, mlt_err, nil)
	testing.expect(t, len(layers) > 1 && slice.is_sorted(layers))
	testing.expect(t, slice.equal(layers, expected))

	_, broken_err := mvt_layers(mvt[:len(mvt) - 1])
	testing.expect(t, broken_err != nil)
}

@(test)
port__fetch__a_segment_is_percent_encoded :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	segment := encode_segment("Noto Sans,a-Z_0.~é")
	testing.expect_value(t, segment, "Noto%20Sans%2Ca-Z_0.~%C3%A9")
}

// A point past the world's edges is in the tiles at the edges.
@(test)
port__tiles__a_point_outside_the_world_is_in_its_last_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	x, y := tile(180, -89, 4)
	testing.expect_value(t, [2]u32{x, y}, [2]u32{15, 15})
	x, y = tile(-181, 89, 4)
	testing.expect_value(t, [2]u32{x, y}, [2]u32{0, 0})
}

// The rest are the tests of fetch.odin and main.odin.

// The stand-in for curl is a shell script, which Windows doesn't run by its name.
when ODIN_OS != .Windows {
	// curl's stand-in: it answers each URL with the code that ends it, a page for
	// any but 204, and nothing for `none`; it keeps its arguments but the last,
	// its configuration's path, beside itself.
	CURL :: `#!/bin/sh
here=${0%/*}
while [ $# -gt 1 ]; do
	printf '[%s]' "$1" >>"$here/arguments"
	shift
done
while read -r key _ value; do
	value=${value#\"}
	value=${value%\"}
	if [ "$key" = url ]; then
		url=$value
		continue
	fi
	code=${url##*/}
	[ "$code" = none ] && continue
	[ "$code" = 204 ] || printf 'page of %s' "$url" >"$value"
	printf '%s %s\n' "$code" "$url"
done <"$1"
exit 22
`

	@(test)
	port__fetch__each_response_is_kept_as_its_code_says :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.in_child_run() {
			// The stand-in is the child's curl.
			dir := testkit.temp_dir(t)
			context.allocator = context.temp_allocator
			curl := support.path_join(dir, "curl")
			executable := os.Permissions_Read_All + os.Permissions_Execute_All
			testing.expect_value(t, os.write_entire_file(curl, CURL, executable), nil)
			run, ok := testkit.child_run(
				t,
				{"port__fetch__each_response_is_kept_as_its_code_says"},
				{fmt.tprintf("PATH=%s:/usr/bin:/bin", dir), fmt.tprintf("MLN_BENCH_SNAPSHOT_TEST_DIR=%s", dir)},
			)
			if ok {
				testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
				testing.expect(t, strings.contains(run.output, "mln-bench-snapshot: downloading 3 files\n"))
			}
			return
		}
		context.allocator = context.temp_allocator
		dir := os.get_env("MLN_BENCH_SNAPSHOT_TEST_DIR", context.allocator)
		downloads := support.path_join(dir, "downloads")
		urls := []string {
			"https://h.test/a/200",
			"https://h.test/a/204",
			"https://h.test/404",
			"h.test/500",
			"https://h.test/none",
		}
		files: [5]Download
		pointers: [5]^Download
		for url, i in urls {
			files[i] = download_make(downloads, url)
			pointers[i] = &files[i]
		}
		read :: proc(downloads, name: string) -> string {
			data, err := os.read_entire_file(support.path_join(downloads, name), context.allocator)
			return string(data) if err == nil else "absent"
		}

		// The second time, everything is there, so curl doesn't run.
		for _ in 0 ..< 2 {
			found, err := fetch(pointers[:3])
			testing.expect_value(t, err, nil)
			testing.expect(t, slice.equal(found, []Found{.Body, .Body, .Missing}))
			testing.expect_value(t, read(downloads, "h.test/a/200/@"), "page of https://h.test/a/200")
			testing.expect_value(t, read(downloads, "h.test/a/204/@"), "")
			testing.expect_value(t, read(downloads, "h.test/404/@.missing"), "")
			testing.expect_value(t, read(downloads, "h.test/404/@"), "absent")
			testing.expect_value(t, read(downloads, "h.test/404/@.part"), "absent")
			testing.expect_value(
				t,
				read(dir, "arguments"),
				`[--parallel][--parallel-max][8][--silent][--show-error][--location][--compressed][--retry][3][--user-agent][mln-rs-bench-fixtures][--write-out][%{response_code} %{url}\n][--config]`,
			)
		}
		testing.expect_value(t, fetch_all(pointers[:3]), "not found:\n  https://h.test/404")
		_, err := fetch(pointers[:])
		testing.expect_value(t, err, "2 downloads failed:\n  h.test/500 (500)\n  https://h.test/none (no response)")
		testing.expect_value(t, read(downloads, "h.test/500/@.part"), "absent")
	}
}

@(test)
port__fetch__a_quoted_text_escapes_quotes_and_backslashes :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	quoted := common.curl_quote(`a"b\c\"é`)
	testing.expect_value(t, quoted, `a\"b\\c\\\"é`)
}

@(test)
port__main__a_download_goes_to_a_path_that_mirrors_its_url :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	paths := [][2]string {
		{"https://h.test/a//../b?q=1/c", "/d/h.test/a/b?q=1/c/@"},
		{"https://h.test/planet/", "/d/h.test/planet/@"},
		{"h.test/./x", "/d/h.test/./x/@"},
	}
	for path in paths {
		download := download_make("/d", path[0])
		testing.expect_value(t, download.url, path[0])
		testing.expect_value(t, download.path, path[1])
	}
}

// The manifest of the published snapshot (upstream/tools/bench/fixtures.json) describes
// its sources and tile sets as this tool does.
@(test)
port__main__the_manifest_describes_the_published_snapshot :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	data, ok := testkit.read_crate_file(t, "", "tools/bench/fixtures.json")
	if !ok {
		return
	}
	manifest, json_err := serde_json.from_slice(data)
	testing.expect(t, json_err == nil)
	expect_json :: proc(t: ^testing.T, value, expected: serde_json.Value, loc := #caller_location) {
		value_text := serde_json.to_string(value)
		testing.expect_value(t, value_text, serde_json.to_string(expected), loc = loc)
	}
	origins := sources("https://tiles.openfreemap.org/sprites/ofm_f384/ofm")
	expect_json(t, origins, serde_json.value_index(manifest, "sources"))

	Case :: struct {
		name:     string,
		set:      Tile_Set,
		encoding: Encoding,
	}
	cases := []Case {
		{"street", STREET, .Mvt},
		{"world", WORLD, .Mvt},
		{"cjk", CJK, .Mvt},
		{"flight", FLIGHT, .Mvt},
		{"street-mlt", STREET, .Mlt},
		{"terrain", TERRAIN, .Webp},
	}
	tile_sets := serde_json.value_index(manifest, "tile_sets")
	for c in cases {
		expected := serde_json.value_index(tile_sets, c.name)
		count, _ := serde_json.value_as_u64(serde_json.value_index(expected, "tiles"))
		tiles := make([]Tile_Entry, count)
		entry := tile_set_entry(c.set, fmt.tprintf("tiles/%s.pmtiles", c.name), c.encoding, tiles)
		expect_json(t, entry, expected)
	}
}

@(test)
port__main__each_earthquake_gets_its_depth :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	path := support.path_join(dir, "q.geojson")
	cases := [][2]string {
		{
			// An object of properties keeps its order; none, or null, becomes one.
			`{"features": [{"properties": {"depth": "x", "m": 1.10}, "geometry": {"coordinates": [1, 2, -3]}}, {"properties": null, "geometry": {"coordinates": [-1e-7, 2, 3.0, 9]}}, {"geometry": {"coordinates": [1, 1, 0.1]}, "id": 2}], "z": 1}`,
			`{"features":[{"properties":{"depth":-3,"m":1.1},"geometry":{"coordinates":[1,2,-3]}},{"properties":{"depth":3.0},"geometry":{"coordinates":[-1e-7,2,3.0,9]}},{"geometry":{"coordinates":[1,1,0.1]},"id":2,"properties":{"depth":0.1}}],"z":1}`,
		},
		{`{"features": {}}`, "the earthquakes aren't a feature collection"},
		{`{}`, "the earthquakes aren't a feature collection"},
		{`{"features": [{"id": "q\"", "geometry": {"coordinates": [1, 2]}}]}`, `an earthquake without a depth: "q\""`},
		{`{"features": [{"geometry": {"coordinates": [1, 2, "3"]}}]}`, "an earthquake without a depth: null"},
		{
			`{"features": [{"geometry": {"coordinates": [1, 2, 3]}, "properties": 1}]}`,
			"cannot access key \"depth\" in an earthquake's properties",
		},
	}
	for c, i in cases {
		testing.expect_value(t, os.write_entire_file(path, c[0]), nil)
		err := with_depths(path)
		if i > 0 {
			testing.expect_value(t, err, c[1])
			continue
		}
		testing.expect_value(t, err, nil)
		text, read_err := os.read_entire_file(path, context.allocator)
		testing.expect_value(t, read_err, nil)
		testing.expect_value(t, string(text), c[1])
	}
}

// Two layers. `place` has {name:en: Tokyo, name: 東京, class: city, rank: 5} and
// {rank: 5, name: A}, `water` {name: 7} and {name: B}.
LABELS :: "\x1a\x6e\x78\x02\x0a\x05\x70\x6c\x61\x63\x65\x12\x11\x12\x08\x00\x00\x01\x01\x02\x02\x03\x03\x18\x01\x22\x03\x09\x02\x04\x12\x0d\x12\x04\x03\x03\x01\x04\x18\x01\x22\x03\x09\x02\x04\x1a\x07\x6e\x61\x6d\x65\x3a\x65\x6e\x1a\x04\x6e\x61\x6d\x65\x1a\x05\x63\x6c\x61\x73\x73\x1a\x04\x72\x61\x6e\x6b\x22\x07\x0a\x05\x54\x6f\x6b\x79\x6f\x22\x08\x0a\x06\xe6\x9d\xb1\xe4\xba\xac\x22\x06\x0a\x04\x63\x69\x74\x79\x22\x02\x28\x05\x22\x03\x0a\x01\x41\x28\x80\x20\x1a\x35\x78\x02\x0a\x05\x77\x61\x74\x65\x72\x12\x0b\x12\x02\x00\x00\x18\x01\x22\x03\x09\x02\x04\x12\x0b\x12\x02\x00\x01\x18\x01\x22\x03\x09\x02\x04\x1a\x04\x6e\x61\x6d\x65\x22\x02\x28\x07\x22\x03\x0a\x01\x42\x28\x80\x20"

labels :: proc() -> []u8 {
	return transmute([]u8)strings.clone(LABELS)
}

@(test)
port__main__label_texts_are_the_strings_that_labels_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	texts, err := label_texts(labels(), {"name", "name:en", "rank"})
	testing.expect_value(t, err, nil)
	testing.expect(t, slice.equal(texts, []string{"東京", "Tokyo", "A", "B"}))
	_, broken_err := label_texts(labels()[:20], {"name"})
	testing.expect(t, broken_err != nil)

	for c in ([]rune{0x3040, 0x30FF, 0x3400, 0x4DBF, 0x4E00, 0x9FFF}) {
		testing.expect(t, is_cjk(c))
	}
	for c in ([]rune{0x303F, 0x3100, 0x33FF, 0x4DC0, 0x4DFF, 0xA000}) {
		testing.expect(t, !is_cjk(c))
	}
}

@(test)
port__main__a_set_needs_tiles_at_each_zoom_and_the_styles_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	set := Tile_Set {
		name     = "x",
		area     = WORLD.area,
		max_zoom = 1,
	}
	tiles := []Tile_Entry{{0, labels()}, {3, labels()}}
	testing.expect_value(t, check_tiles(set, tiles, {"place", "water"}), nil)
	testing.expect_value(
		t,
		check_tiles(set, tiles, {"a", "place", "road", "water"}),
		`x's tiles lack the style's layers ["a", "road"]`,
	)
	testing.expect_value(t, check_tiles(set, tiles[:1], {}), "x has no tile at zoom 1")
	testing.expect_value(t, check_tiles(set, tiles[1:], {}), "x has no tile at zoom 0")
	testing.expect(t, check_tiles(set, {tiles[0], {3, labels()[:20]}}, {}) != nil)
	// The world to zoom 4 doesn't have the layers of high zooms.
	set.name = WORLD.name
	testing.expect_value(t, check_tiles(set, tiles, {"a"}), nil)
}

// Writes the response to `url`, or remembers with nil that there is none, as
// `fetch` would have.
respond :: proc(t: ^testing.T, downloads, url: string, body: Maybe(string)) {
	download := download_make(downloads, url)
	directory, _ := os.split_path(download.path)
	testing.expect_value(t, common.make_directories(directory), nil)
	path := download.path
	if body == nil {
		path = strings.concatenate({path, ".missing"})
	}
	testing.expect_value(t, os.write_entire_file(path, body.? or_else ""), nil)
}

@(test)
port__main__the_tiles_of_a_set_leave_out_empty_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	downloads := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	PLANET :: "https://tiles.openfreemap.org/planet/20261115_080022_pt"
	for tile in ([]string{"0/0/0", "1/0/0", "1/0/1", "1/1/0", "1/1/1"}) {
		respond(t, downloads, fmt.tprintf("%s/%s.pbf", PLANET, tile), tile if tile != "1/0/1" else "")
	}
	set := Tile_Set {
		name     = "x",
		area     = WORLD.area,
		max_zoom = 1,
	}
	tiles, err := fetch_tiles(downloads, set)
	testing.expect_value(t, err, nil)
	// By id, which goes around the zoom along a Hilbert curve.
	if testing.expect_value(t, len(tiles), 4) {
		expected := []Tile_Entry {
			{0, transmute([]u8)string("0/0/0")},
			{1, transmute([]u8)string("1/0/0")},
			{3, transmute([]u8)string("1/1/1")},
			{4, transmute([]u8)string("1/1/0")},
		}
		for entry, i in tiles {
			testing.expect_value(t, entry.id, expected[i].id)
			testing.expect_value(t, string(entry.data), string(expected[i].data))
		}
	}
}

@(test)
port__main__each_zoom_needs_a_terrain_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	downloads := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	coords := tile_set_tiles(TERRAIN)
	url_of :: proc(coord: pmtiles.Tile_Coord) -> string {
		z, x, y := coord.z, coord.x, coord.y
		return fmt.tprintf("https://tiles.mapterhorn.com/%d/%d/%d.webp", z, x, y)
	}
	// The first tile of each zoom and all four of zoom 1 are there.
	next := u8(0)
	for coord in coords {
		first := coord.z == next
		next += 1 if first else 0
		there := first || coord.z == 1
		respond(t, downloads, url_of(coord), fmt.tprintf("RIFF%s", url_of(coord)) if there else nil)
	}
	tiles, err := fetch_terrain(downloads)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(tiles), 16)
	for entry, i in tiles {
		coord := pmtiles.tile_coord_from_tile_id(entry.id)
		testing.expect(t, i == 0 || tiles[i - 1].id < entry.id)
		testing.expect_value(t, string(entry.data), fmt.tprintf("RIFF%s", url_of(coord)))
	}

	last := coords[len(coords) - 1]
	respond(t, downloads, url_of(last), "RIF")
	_, image_err := fetch_terrain(downloads)
	testing.expect_value(t, image_err, fmt.tprintf("%s isn't a WebP image", url_of(last)))

	world := download_make(downloads, url_of(coords[0]))
	testing.expect_value(t, os.remove(world.path), nil)
	respond(t, downloads, url_of(coords[0]), nil)
	respond(t, downloads, url_of(last), "RIFF")
	_, zoom_err := fetch_terrain(downloads)
	testing.expect_value(t, zoom_err, "terrain has no tile at zoom 0")
}

// Every tile is encoded, in order, on however many threads; the first error,
// in the tiles' order, is the one reported.
@(test)
port__main__every_tile_is_encoded :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	// Its threads allocate from it.
	context.allocator = support.process_allocator()
	mvt, mvt_ok := testkit.read_crate_file(t, "", "testdata/test/fixtures/api/assets/streets/10-163-395.vector.pbf")
	if !mvt_ok {
		return
	}
	bodies := [][]u8{mvt, labels()}
	encoded: [2][dynamic]u8
	for body, i in bodies {
		err: Maybe(string)
		encoded[i], err = encode_mlt(body)
		testing.expect_value(t, err, nil)
	}
	tiles: [67]Tile_Entry
	for &entry, i in tiles {
		entry = {pmtiles.Tile_Id(i * 3), bodies[0 if i % 16 == 0 else 1]}
	}
	for count in ([]int{0, 1, 67}) {
		mlt, err := encode_all(tiles[:count])
		testing.expect_value(t, err, nil)
		if !testing.expect_value(t, len(mlt), count) {
			continue
		}
		for entry, i in mlt {
			testing.expect_value(t, entry.id, tiles[i].id)
			testing.expect(t, slice.equal(entry.data, encoded[0 if i % 16 == 0 else 1][:]))
		}
	}

	tiles[2].data = labels()[:20]
	tiles[60].data = transmute([]u8)string("hello")
	_, first_err := encode_mlt(tiles[2].data)
	_, last_err := encode_mlt(tiles[60].data)
	testing.expect(t, first_err != nil && last_err != nil && first_err != last_err)
	_, err := encode_all(tiles[:])
	testing.expect_value(t, err, first_err)
}

@(test)
port__main__files_are_listed_by_path_with_their_hashes :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	for file in ([][2]string{{"b", "abc"}, {"a/é/z", "z"}, {"a.txt", ""}, {"a/x", "abc"}}) {
		path := support.path_join(dir, file[0])
		directory, _ := os.split_path(path)
		testing.expect_value(t, common.make_directories(directory), nil)
		testing.expect_value(t, os.write_entire_file(path, file[1]), nil)
	}
	files, err := list_files(dir)
	testing.expect_value(t, err, nil)
	list: serde_json.Value = serde_json.Array(files)
	testing.expect_value(
		t,
		serde_json.to_string(list),
		`[{"path":"a.txt","size":0,"sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"},{"path":"a/x","size":3,"sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"},{"path":"a/é/z","size":1,"sha256":"594e519ae499312b29433b7dd8a97ff068defcba9755b6d5d00e84c524d67b06"},{"path":"b","size":3,"sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}]`,
	)
	absent := support.path_join(dir, "absent")
	_, absent_err := list_files(absent)
	testing.expect_value(t, absent_err, fmt.tprintf("%s: %s", absent, testkit.MISSING_FILE_TEXT))
}
