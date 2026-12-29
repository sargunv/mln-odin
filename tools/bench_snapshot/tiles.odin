package mln_tools_bench_snapshot

// The snapshot's tile sets: which tiles each holds, and their archives.

import "base:intrinsics"

import "core:bytes"
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"

import "mln:support"
import mlt_core "mln:third_party/mlt_core"
import pmtiles "mln:third_party/pmtiles"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// One tile. A set of tiles is a `[dynamic]Tile_Entry` sorted by `id`, each id
// once.
@(private)
Tile_Entry :: struct {
	id:   pmtiles.Tile_Id,
	data: []u8,
}

// Sorts the tiles by id; each id must be there once.
@(private)
tile_entries_sort :: proc(tiles: []Tile_Entry) {
	slice.sort_by_key(tiles, proc(entry: Tile_Entry) -> pmtiles.Tile_Id {return entry.id})
}

// Writes the coordinate of `id`: `TileCoord { z: 1, x: 0, y: 0 }`.
@(private)
tile_coord_debug_format :: proc(b: ^strings.Builder, id: pmtiles.Tile_Id) {
	coord := pmtiles.tile_coord_from_tile_id(id)
	fmt.sbprintf(b, "TileCoord {{ z: %d, x: %d, y: %d }}", coord.z, coord.x, coord.y)
}

// A tile set: a pyramid over an area, or the whole world.
//
// Every tile set is a constant, so its procs take it by value.
@(private)
Tile_Set :: struct {
	// The archive's name, `tiles/<name>.pmtiles`.
	name:        string,
	// West, south, east, north, in degrees. A camera centered in it sees
	// only tiles of the set.
	area:        [4]f64,
	max_zoom:    u8,
	// What the tiles are for, for the manifest.
	description: string,
}

// Central San Francisco: the city, wide enough for a camera to fly over.
@(private)
STREET :: Tile_Set {
	name        = "street",
	area        = {-122.515, 37.705, -122.355, 37.815},
	max_zoom    = 14,
	description = "OpenMapTiles vector tiles of central San Francisco, zooms 0 to 14",
}

// The whole world, for the globe.
@(private)
WORLD :: Tile_Set {
	name        = "world",
	area        = {-180.0, -85.051_128_779_806_59, 180.0, 85.051_128_779_806_59},
	max_zoom    = 4,
	description = "OpenMapTiles vector tiles of the whole world, zooms 0 to 4",
}

// Elevation over the street set's area, for hillshading and color relief.
@(private)
TERRAIN :: Tile_Set {
	name        = "terrain",
	area        = STREET.area,
	max_zoom    = 12,
	description = "Mapterhorn's terrain tiles of central San Francisco, Terrarium-encoded WebP of 512 pixels, zooms 0 to 12",
}

// The world's tiles to zoom 4 with San Francisco's and Tokyo's to 14, in
// one archive, for a flight from one city to the other. Its tiles are
// those of `STREET`, `WORLD` and `CJK`; it has none of its own.
@(private)
FLIGHT :: Tile_Set {
	name        = "flight",
	area        = WORLD.area,
	max_zoom    = 14,
	description = "OpenMapTiles vector tiles of the whole world, zooms 0 to 4, and of central San Francisco and central Tokyo, zooms 0 to 14, for a flight from one city to the other",
}

// Central Tokyo, whose names are in Japanese script.
@(private)
CJK :: Tile_Set {
	name        = "cjk",
	area        = {139.74, 35.665, 139.79, 35.70},
	max_zoom    = 14,
	description = "OpenMapTiles vector tiles of central Tokyo, zooms 0 to 14, with names in Japanese script",
}

// Every tile of the set, by zoom: at each zoom, the tiles over the area
// and one more on each side, so that a camera centered in the area sees
// no tile the set lacks when its view is at most two tiles across.
@(private)
tile_set_tiles :: proc(set: Tile_Set) -> []pmtiles.Tile_Coord {
	tiles := make([dynamic]pmtiles.Tile_Coord)
	for z in 0 ..= set.max_zoom {
		top_left, bottom_right := tile_set_range(set, z)
		for x in top_left.x ..= bottom_right.x {
			for y in top_left.y ..= bottom_right.y {
				coord, err := pmtiles.tile_coord_make(z, x, y)
				assert(err == nil, "a tile in the world") // The range stays within the zoom's tiles.
				append(&tiles, coord)
			}
		}
	}
	return tiles[:]
}

// The first and last column and row at zoom `z`: `top_left` is the first
// column and row, `bottom_right` the last.
@(private = "file")
tile_set_range :: proc(set: Tile_Set, z: u8) -> (top_left: [2]u32, bottom_right: [2]u32) {
	west, south, east, north := set.area[0], set.area[1], set.area[2], set.area[3]
	last := u32(1) << z - 1
	x0, y0 := tile(west, north, z)
	x1, y1 := tile(east, south, z)
	return {intrinsics.saturating_sub(x0, 1), intrinsics.saturating_sub(y0, 1)}, {min(x1 + 1, last), min(y1 + 1, last)}
}

// West, south, east and north of the set's tiles at its last zoom: the
// archive's bounds, outside which a map requests no tile.
@(private)
tile_set_bounds :: proc(set: Tile_Set) -> [4]f64 {
	top_left, bottom_right := tile_set_range(set, set.max_zoom)
	west, north := corner(top_left.x, top_left.y, set.max_zoom)
	east, south := corner(bottom_right.x + 1, bottom_right.y + 1, set.max_zoom)
	return {west, south, east, north}
}

@(private)
tile_set_center :: proc(set: Tile_Set) -> [2]f64 {
	west, south, east, north := set.area[0], set.area[1], set.area[2], set.area[3]
	return {support.midpoint(west, east), support.midpoint(south, north)}
}

// The tile at zoom `z` that holds a point.
@(private)
tile :: proc(lon, lat: f64, z: u8) -> (x, y: u32) {
	n := f64(u32(1) << z)
	phi := math.to_radians(lat)
	column := (lon + 180.0) / 360.0 * n
	row := (1.0 - libc.log(libc.tan(phi) + 1.0 / math.cos(phi)) / math.PI) / 2.0 * n
	last := n - 1.0
	x = support.saturating_cast(u32, support.clamp_nan(support.floor(column), 0.0, last))
	y = support.saturating_cast(u32, support.clamp_nan(support.floor(row), 0.0, last))
	return x, y
}

// The north-west corner of tile `x`, `y` at zoom `z`, as longitude and latitude.
@(private = "file")
corner :: proc(x, y: u32, z: u8) -> (lon, lat: f64) {
	n := f64(u32(1) << z)
	lon = f64(x) / n * 360.0 - 180.0
	lat = math.to_degrees(libc.atan(libc.sinh(math.PI * (1.0 - 2.0 * f64(y) / n))))
	return lon, lat
}

// How an archive's tiles are encoded.
@(private)
Encoding :: enum {
	// Mapbox Vector Tiles, gzipped as tile servers serve them.
	Mvt,
	// MapLibre Tiles, stored as they are.
	Mlt,
	// WebP images, stored as they are.
	Webp,
}

// Writes an archive of `tiles` (uncompressed, sorted by id), with
// `metadata`, for `set`. The error text lives in temp memory.
@(private)
tiles_write_archive :: proc(
	path_: string,
	set: Tile_Set,
	encoding: Encoding,
	tiles: []Tile_Entry,
	metadata: ^serde_json.Value,
) -> Maybe(string) {
	file, create_err := os.create(path_)
	if create_err != nil {
		return common.path_error(path_, create_err)
	}
	defer os.close(file)
	@(static, rodata)
	tile_types := [Encoding]pmtiles.Tile_Type {
		.Mvt  = .Mvt,
		.Mlt  = .Mlt,
		.Webp = .Webp,
	}
	bounds := tile_set_bounds(set)
	center := tile_set_center(set)
	builder := pmtiles.pm_tiles_writer_make(tile_types[encoding])
	builder = pmtiles.pm_tiles_writer_tile_compression(builder, .Gzip if encoding == .Mvt else .None)
	builder = pmtiles.pm_tiles_writer_min_zoom(builder, 0)
	builder = pmtiles.pm_tiles_writer_max_zoom(builder, set.max_zoom)
	builder = pmtiles.pm_tiles_writer_bounds(builder, bounds[0], bounds[1], bounds[2], bounds[3])
	builder = pmtiles.pm_tiles_writer_center(builder, center[0], center[1])
	builder = pmtiles.pm_tiles_writer_center_zoom(builder, min(set.max_zoom, 12))
	builder = pmtiles.pm_tiles_writer_metadata(builder, serde_json.to_string(metadata^))
	writer, writer_err := pmtiles.pm_tiles_stream_writer_make(builder, os.to_stream(file))
	if writer_err != nil {
		return archive_error(path_, writer_err)
	}
	for entry in tiles {
		coord := pmtiles.tile_coord_from_tile_id(entry.id)
		if err := pmtiles.pm_tiles_stream_writer_add_tile(&writer, coord, entry.data); err != nil {
			pmtiles.pm_tiles_stream_writer_destroy(&writer)
			return archive_error(path_, err)
		}
	}
	return archive_error(path_, pmtiles.pm_tiles_stream_writer_finalize(writer))
}

// `<path>: <error>`, or nil for a nil error. The text lives in temp memory.
@(private = "file")
archive_error :: proc(path_: string, err: pmtiles.Pmt_Error) -> Maybe(string) {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, path_)
	strings.write_string(&b, ": ")
	pmtiles.pmt_error_format(&b, err)
	return strings.to_string(b)
}

// Reads an archive back, and checks that it holds each of `expected`'s
// tiles with the same bytes. The error text lives in temp memory.
@(private)
check_archive :: proc(path_: string, expected: []Tile_Entry) -> Maybe(string) {
	reader, reader_err := pmtiles.pm_tiles_reader_make_with_path(path_)
	if reader_err != nil {
		return archive_error(path_, reader_err)
	}
	defer pmtiles.pm_tiles_reader_destroy(&reader)
	for entry in expected {
		tile, err := pmtiles.pm_tiles_reader_get_tile_decompressed(&reader, entry.id)
		if err != nil {
			return archive_error(path_, err)
		}
		data, ok := tile.?
		defer delete(data)
		if !ok || !bytes.equal(data, entry.data) {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, path_)
			strings.write_string(&b, ": tile ")
			tile_coord_debug_format(&b, entry.id)
			strings.write_string(&b, " doesn't read back")
			return strings.to_string(b)
		}
	}
	return nil
}

// The text of `err`, or nil for a nil error. It lives in temp memory.
@(private)
mlt_error_to_string :: proc(err: mlt_core.Mlt_Error) -> Maybe(string) {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	mlt_core.mlt_error_format(&b, err)
	return strings.to_string(b)
}

// The names of an MVT tile's layers, sorted, each once. The error text lives in
// temp memory.
@(private)
mvt_layers :: proc(data: []u8) -> (layers: []string, err: Maybe(string)) {
	tile_layers, mvt_err := mlt_core.mvt_to_tile_layers(data)
	defer tile_layers_destroy(&tile_layers)
	mlt_error_to_string(mvt_err) or_return
	list := make([dynamic]string)
	for &layer in tile_layers {
		string_set_insert(&list, layer.name)
	}
	return list[:], nil
}

// The names of an MLT tile's layers, sorted, each once. The error text lives in
// temp memory.
@(private)
mlt_layers :: proc(data: []u8) -> (layers: []string, err: Maybe(string)) {
	parser := mlt_core.parser_default()
	parsed, parse_err := mlt_core.parser_parse_layers(&parser, data)
	defer {
		support.destroy_list(&parsed, mlt_core.layer_destroy)
	}
	mlt_error_to_string(parse_err) or_return
	list := make([dynamic]string)
	for &layer in parsed {
		if name, ok := mlt_core.layer_name(&layer); ok {
			string_set_insert(&list, name)
		}
	}
	return list[:], nil
}

@(private = "file")
tile_layers_destroy :: proc(layers: ^[dynamic]mlt_core.Tile_Layer) {
	support.destroy_all(layers[:], mlt_core.tile_layer_destroy)
	delete(layers^)
	layers^ = nil
}

// `mvt` as MLT, every polygon with the triangles that draw it, and no FastPFOR,
// so the benchmarks' tiles stay as they were recorded.
//
// The error text lives in temp memory.
@(private)
encode_mlt :: proc(mvt: []u8) -> (mlt: [dynamic]u8, err: Maybe(string)) {
	config := mlt_core.encoder_config_from_profile(mlt_core.Profile_Native(.Offline))
	config = mlt_core.encoder_config_with_tessellation(config, mlt_core.Tessellation_Always{})
	config = mlt_core.encoder_config_with_fastpfor(config, false)
	tile_layers, mvt_err := mlt_core.mvt_to_tile_layers(mvt)
	defer tile_layers_destroy(&tile_layers)
	mlt_error_to_string(mvt_err) or_return
	mlt = make([dynamic]u8)
	for &layer in tile_layers {
		bytes_, encode_err := mlt_core.tile_layer_encode(&layer, config)
		defer delete(bytes_)
		mlt_error_to_string(encode_err) or_return
		append(&mlt, ..bytes_[:])
	}
	return mlt, nil
}

// `value[key]` for `json_object` to take: a copy, but for a string, which
// `json_object` copies itself.
@(private = "file")
member_copy :: proc(value: serde_json.Value, key: string) -> serde_json.Value {
	member := serde_json.value_index(value, key)
	if serde_json.value_is_string(member) {
		return member
	}
	return serde_json.value_clone(member)
}

// The metadata of an archive: the planet's TileJSON's description of its
// layers and attribution.
@(private)
metadata :: proc(set: Tile_Set, encoding: Encoding, tilejson: ^serde_json.Value) -> serde_json.Value {
	name := fmt.tprintf("%s-mlt", set.name) if encoding == .Mlt else set.name
	return serde_json.json_object(
		{"name", name},
		{"description", set.description},
		{"attribution", member_copy(tilejson^, "attribution")},
		{"version", member_copy(tilejson^, "version")},
		{"vector_layers", member_copy(tilejson^, "vector_layers")},
	)
}
