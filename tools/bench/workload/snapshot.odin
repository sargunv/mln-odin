package mln_tools_bench_workload

// The installed fixture snapshot, as a map reads it.
//
// The styles are built from the snapshot's `styles/liberty.json`, a file of the
// user's cache, so a file that can't be read or isn't the style it should be is
// an error.

import "base:runtime"

import "core:fmt"
import "core:os"
import "core:strings"

import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// The snapshot's tile sets.
Tiles :: enum {
	// Central San Francisco, zooms 0 to 14.
	Street,
	// The street tiles as MLT.
	Street_Mlt,
	// The whole world, zooms 0 to 4.
	World,
	// Central Tokyo, zooms 0 to 14, its names in Japanese script.
	Cjk,
	// The world to zoom 4, with central San Francisco and central Tokyo to
	// zoom 14, for a flight from one city to the other.
	Flight,
	// Elevation of central San Francisco, zooms 0 to 12: Terrarium-encoded
	// WebP images of 512 pixels.
	Terrain,
}

// The set's name in the manifest.
@(require_results)
tiles_name :: proc(self: Tiles) -> string {
	@(static, rodata)
	names := [Tiles]string {
		.Street     = "street",
		.Street_Mlt = "street-mlt",
		.World      = "world",
		.Cjk        = "cjk",
		.Flight     = "flight",
		.Terrain    = "terrain",
	}
	return names[self]
}

// The installed snapshot of `manifest_current`. Free it with
// `snapshot_destroy`.
Snapshot :: struct {
	dir:       string, // Owned.
	manifest:  ^Manifest, // Borrowed: valid for the process.
	allocator: runtime.Allocator,
}

snapshot_destroy :: proc(self: ^Snapshot) {
	delete(self.dir, self.allocator)
	self^ = {}
}

// The snapshot, where it's installed. Fails, naming the command that
// installs it, when it isn't.
//
// Returns memory from `allocator`; free it with `snapshot_destroy`. The error
// text lives in temp memory.
@(require_results)
snapshot_find :: proc(allocator := context.allocator) -> (snapshot: Snapshot, err: Maybe(string)) {
	manifest := manifest_current()
	root := cache_root(context.temp_allocator) or_return
	return snapshot_find_in(manifest, root, allocator)
}

// `manifest` must outlive the snapshot.
@(private, require_results)
snapshot_find_in :: proc(
	manifest: ^Manifest,
	root: string,
	allocator := context.allocator,
) -> (
	snapshot: Snapshot,
	err: Maybe(string),
) {
	dir := support.path_join(root, manifest.hash, allocator)
	if !os.is_directory(dir) {
		delete(dir, allocator)
		message := []string {
			"the benchmark fixtures (snapshot ",
			manifest.snapshot,
			") aren't installed in ",
			root,
			": run `mise run bench:fixtures` (" + CACHE_VARIABLE + " names another directory)",
		}
		return {}, strings.concatenate(message, context.temp_allocator)
	}
	return {dir = dir, manifest = manifest, allocator = allocator}, nil
}

// The file at `path` in the snapshot, such as
// `geojson/ne_10m_admin_0_countries.geojson`. Ends the program for a path the
// manifest doesn't name. Returns memory from `allocator`.
@(require_results)
snapshot_path :: proc(self: ^Snapshot, path: string, allocator := context.allocator) -> string {
	named := manifest_file(self.manifest, path) != nil
	fmt.ensuref(named, "the fixtures have no %s", path) // lint: panic (`path` is the caller's own)
	return support.path_join(self.dir, path, allocator)
}

// The file at `path` in the snapshot, read. Fails for a path the manifest
// doesn't name, or a file that can't be read. Returns memory from `allocator`;
// the error text lives in temp memory.
@(require_results)
snapshot_read :: proc(
	self: ^Snapshot,
	path: string,
	allocator := context.allocator,
) -> (
	content: [dynamic]u8,
	err: Maybe(string),
) {
	// `snapshot_path` would end the program.
	if manifest_file(self.manifest, path) == nil {
		return nil, fmt.tprintf("the fixtures have no %s", path)
	}
	full_path := snapshot_path(self, path, context.temp_allocator)
	data, read_err := os.read_entire_file(full_path, allocator)
	if read_err != nil {
		return nil, common.path_error(full_path, read_err)
	}
	array := runtime.Raw_Dynamic_Array {
		data      = raw_data(data),
		len       = len(data),
		cap       = len(data),
		allocator = allocator,
	}
	return transmute([dynamic]u8)array, nil
}

// OpenFreeMap's Liberty style, its vector source on `tiles`, as JSON. Its URLs
// are `asset://` URLs of the snapshot.
//
// Fails when the snapshot's style can't be read or isn't the Liberty style, as
// every proc below that returns a style and an error does. Returns memory from
// `allocator`; the error text lives in temp memory.
@(require_results)
snapshot_style :: proc(
	self: ^Snapshot,
	tiles: Tiles,
	allocator := context.allocator,
) -> (
	style: string,
	err: Maybe(string),
) {
	value := snapshot_style_value(self, tiles, allocator) or_return
	defer serde_json.value_destroy(&value, allocator)
	return serde_json.to_string(value, allocator), nil
}

// `snapshot_style` as a JSON value, to change. Returns memory from
// `allocator`; free it with `serde_json.value_destroy`.
@(require_results)
snapshot_style_value :: proc(
	self: ^Snapshot,
	tiles: Tiles,
	allocator := context.allocator,
) -> (
	style: serde_json.Value,
	err: Maybe(string),
) {
	text := snapshot_read(self, "styles/liberty.json", allocator) or_return
	defer delete(text)
	style = style_from_slice(text[:], allocator) or_return
	url := strings.concatenate({"pmtiles://asset://", snapshot_tile_set(self, tiles).archive}, allocator)
	if err = style_set(&style, {"sources", "openmaptiles", "url"}, url, allocator); err != nil {
		serde_json.value_destroy(&style, allocator)
		return nil, err
	}
	return style, nil
}

// A `raster-dem` source of the terrain tiles. Returns memory from
// `allocator`; free it with `serde_json.value_destroy`.
@(require_results)
snapshot_terrain_source :: proc(self: ^Snapshot, allocator := context.allocator) -> serde_json.Value {
	return serde_json.json_object(
		{"type", "raster-dem"},
		{
			"url",
			strings.concatenate(
				{"pmtiles://asset://", snapshot_tile_set(self, .Terrain).archive},
				context.temp_allocator,
			),
		},
		{"encoding", "terrarium"},
		{"tileSize", u64(512)},
		allocator = allocator,
	)
}

// A GeoJSON source of the earthquakes of October 2026, 11,342 points
// with their magnitude (`mag`) among their properties. Returns memory from
// `allocator`; free it with `serde_json.value_destroy`.
@(require_results)
snapshot_earthquakes_source :: proc(self: ^Snapshot, allocator := context.allocator) -> serde_json.Value {
	return serde_json.json_object({"type", "geojson"}, {"data", "asset://" + EARTHQUAKES}, allocator = allocator)
}

// Liberty over the world's tiles, with the earthquakes drawn as an
// application that maps them draws them, below the labels: a heatmap of
// them weighted by magnitude that fades out from zoom 7 to 9, and from
// zoom 7 a circle for each, sized by magnitude and coloured by depth.
@(require_results)
snapshot_earthquakes_style :: proc(
	self: ^Snapshot,
	allocator := context.allocator,
) -> (
	style: string,
	err: Maybe(string),
) {
	context.allocator = allocator // what the JSON below is made from
	value := snapshot_style_value(self, .World) or_return
	defer serde_json.value_destroy(&value)
	style_set(&value, {"sources", "earthquakes"}, snapshot_earthquakes_source(self)) or_return
	heatmap := serde_json.json_object(
		{"id", "earthquakes-heat"},
		{"type", "heatmap"},
		{"source", "earthquakes"},
		{"maxzoom", u64(9)},
		{
			"paint",
			serde_json.json_object(
				{
					"heatmap-weight",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("get", "mag"),
						u64(0),
						u64(0),
						u64(6),
						u64(1),
					),
				},
				{
					"heatmap-intensity",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("zoom"),
						u64(0),
						u64(1),
						u64(9),
						u64(3),
					),
				},
				{
					"heatmap-color",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("heatmap-density"),
						u64(0),
						"rgba(33,102,172,0)",
						f64(0.2),
						"rgb(103,169,207)",
						f64(0.4),
						"rgb(209,229,240)",
						f64(0.6),
						"rgb(253,219,199)",
						f64(0.8),
						"rgb(239,138,98)",
						u64(1),
						"rgb(178,24,43)",
					),
				},
				{
					"heatmap-radius",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("zoom"),
						u64(0),
						u64(2),
						u64(9),
						u64(20),
					),
				},
				{
					"heatmap-opacity",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("zoom"),
						u64(7),
						u64(1),
						u64(9),
						u64(0),
					),
				},
			),
		},
	)
	circles := serde_json.json_object(
		{"id", "earthquakes-point"},
		{"type", "circle"},
		{"source", "earthquakes"},
		{"minzoom", u64(7)},
		{
			"paint",
			serde_json.json_object(
				{
					"circle-radius",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("zoom"),
						u64(7),
						serde_json.json_array(
							"interpolate",
							serde_json.json_array("linear"),
							serde_json.json_array("get", "mag"),
							u64(1),
							u64(1),
							u64(6),
							u64(4),
						),
						u64(16),
						serde_json.json_array(
							"interpolate",
							serde_json.json_array("linear"),
							serde_json.json_array("get", "mag"),
							u64(1),
							u64(5),
							u64(6),
							u64(50),
						),
					),
				},
				{
					"circle-color",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("coalesce", serde_json.json_array("get", "depth"), u64(0)),
						u64(0),
						"rgb(178,24,43)",
						u64(50),
						"rgb(239,138,98)",
						u64(300),
						"rgb(103,169,207)",
					),
				},
				{"circle-stroke-color", "white"},
				{"circle-stroke-width", u64(1)},
				{
					"circle-opacity",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("zoom"),
						u64(7),
						u64(0),
						u64(8),
						u64(1),
					),
				},
			),
		},
	)
	insert_below_labels(&value, {heatmap, circles}) or_return
	return serde_json.to_string(value), nil
}

// Liberty over the street tiles, shaded by the terrain as an outdoors
// map is: its land tinted by elevation (color relief) and hillshaded,
// both above the land cover and below the roads.
@(require_results)
snapshot_terrain_style :: proc(
	self: ^Snapshot,
	allocator := context.allocator,
) -> (
	style: string,
	err: Maybe(string),
) {
	context.allocator = allocator // what the JSON below is made from
	value := snapshot_style_value(self, .Street) or_return
	defer serde_json.value_destroy(&value)
	style_set(&value, {"sources", "terrain"}, snapshot_terrain_source(self)) or_return
	layers := style_layers(&value) or_return
	roads := -1
	for layer, i in layers {
		if source_layer, ok := serde_json.value_index(layer, "source-layer").(string);
		   ok && source_layer == "transportation" {
			roads = i
			break
		}
	}
	if roads < 0 {
		return "", "Liberty draws roads"
	}
	relief := serde_json.json_object(
		{"id", "terrain-relief"},
		{"type", "color-relief"},
		{"source", "terrain"},
		{
			"paint",
			serde_json.json_object(
				{
					"color-relief-color",
					serde_json.json_array(
						"interpolate",
						serde_json.json_array("linear"),
						serde_json.json_array("elevation"),
						u64(0),
						"rgba(112,153,89,0.3)",
						u64(100),
						"rgba(242,238,162,0.3)",
						u64(250),
						"rgba(222,184,135,0.3)",
						u64(500),
						"rgba(166,123,91,0.3)",
					),
				},
			),
		},
	)
	hillshade := serde_json.json_object(
		{"id", "terrain-hillshade"},
		{"type", "hillshade"},
		{"source", "terrain"},
		{"paint", serde_json.json_object({"hillshade-exaggeration", f64(0.5)}, {"hillshade-shadow-color", "#473B24"})},
	)
	inject_at(layers, roads, relief, hillshade)
	return serde_json.to_string(value), nil
}

// `snapshot_terrain_style` in 3D: the terrain tiles that shade it
// also raise its ground, which its fills, lines, color relief and
// hillshade drape over and its labels stand on.
@(require_results)
snapshot_terrain_3d_style :: proc(
	self: ^Snapshot,
	allocator := context.allocator,
) -> (
	style: string,
	err: Maybe(string),
) {
	context.allocator = allocator // what the JSON below is made from
	text := snapshot_terrain_style(self) or_return
	defer delete(text)
	value := style_from_slice(transmute([]u8)text, allocator) or_return
	defer serde_json.value_destroy(&value)
	style_set(&value, {"terrain"}, serde_json.json_object({"source", "terrain"})) or_return
	return serde_json.to_string(value), nil
}

// Liberty over the street tiles with its POI labels placed as many
// styles place them: each tries the anchors below, beside and above its
// icon (`text-variable-anchor`) instead of one.
@(require_results)
snapshot_labels_style :: proc(self: ^Snapshot, allocator := context.allocator) -> (style: string, err: Maybe(string)) {
	context.allocator = allocator // what the JSON below is made from
	value := snapshot_style_value(self, .Street) or_return
	defer serde_json.value_destroy(&value)
	layers := style_layers(&value) or_return
	for &layer in layers {
		source_layer := serde_json.value_index(layer, "source-layer").(string) or_continue
		if source_layer != "poi" {
			continue
		}
		member := index_or_insert(&layer, "layout", allocator) or_return
		layout, ok := &member.(serde_json.Object)
		if !ok {
			return "", "a POI layer's layout"
		}
		remove :: proc(layout: ^serde_json.Object, key: string) {
			removed, _ := serde_json.object_remove(layout, key)
			serde_json.value_destroy(&removed)
		}
		insert :: proc(layout: ^serde_json.Object, key: string, value: serde_json.Value) {
			old, _ := serde_json.object_insert(layout, strings.clone(key), value)
			serde_json.value_destroy(&old)
		}
		remove(layout, "text-anchor")
		remove(layout, "text-offset")
		insert(layout, "text-variable-anchor", serde_json.json_array("top", "bottom", "left", "right"))
		insert(layout, "text-radial-offset", f64(0.8))
		insert(layout, "text-justify", serde_json.value_from_str("auto"))
	}
	return serde_json.to_string(value), nil
}

// The style over the world's tiles, on the globe.
@(require_results)
snapshot_globe_style :: proc(self: ^Snapshot, allocator := context.allocator) -> (style: string, err: Maybe(string)) {
	context.allocator = allocator // what the JSON below is made from
	value := snapshot_style_value(self, .World) or_return
	defer serde_json.value_destroy(&value)
	style_set(&value, {"projection"}, serde_json.json_object({"type", "globe"})) or_return
	return serde_json.to_string(value), nil
}

// The style over the street tiles, in `projection`, such as `globe`.
@(require_results)
snapshot_street_style_in :: proc(
	self: ^Snapshot,
	projection: string,
	allocator := context.allocator,
) -> (
	style: string,
	err: Maybe(string),
) {
	context.allocator = allocator // what the JSON below is made from
	value := snapshot_style_value(self, .Street) or_return
	defer serde_json.value_destroy(&value)
	style_set(&value, {"projection"}, serde_json.json_object({"type", projection})) or_return
	return serde_json.to_string(value), nil
}

// The style over the world's tiles, in the identity projection, a
// registered one. The map asks for the tiles of the identity's grid, and
// the world's archive has a tile for every id to zoom 4, so the map draws
// Web Mercator's tiles in the places of the identity's.
@(require_results)
snapshot_identity_style :: proc(
	self: ^Snapshot,
	allocator := context.allocator,
) -> (
	style: string,
	err: Maybe(string),
) {
	context.allocator = allocator // what the JSON below is made from
	value := snapshot_style_value(self, .World) or_return
	defer serde_json.value_destroy(&value)
	style_set(&value, {"projection"}, serde_json.json_object({"type", "identity"})) or_return
	return serde_json.to_string(value), nil
}

// Natural Earth's countries as a thematic map draws them, in the
// identity projection: a GeoJSON source of them over a plain sea, each
// country outlined and filled in one of seven colors by its `MAPCOLOR7`,
// which gives countries that share a border different ones. Returns memory
// from `allocator`.
@(require_results)
snapshot_countries_identity_style :: proc(self: ^Snapshot, allocator := context.allocator) -> string {
	context.allocator = allocator // what the JSON below is made from
	value := serde_json.json_object(
		{"version", u64(8)},
		{"projection", serde_json.json_object({"type", "identity"})},
		{
			"sources",
			serde_json.json_object(
				{"countries", serde_json.json_object({"type", "geojson"}, {"data", "asset://" + COUNTRIES})},
			),
		},
		{
			"layers",
			serde_json.json_array(
				serde_json.json_object(
					{"id", "sea"},
					{"type", "background"},
					{"paint", serde_json.json_object({"background-color", "#dce8f2"})},
				),
				serde_json.json_object(
					{"id", "countries"},
					{"type", "fill"},
					{"source", "countries"},
					{
						"paint",
						serde_json.json_object(
							{
								"fill-color",
								serde_json.json_array(
									"match",
									serde_json.json_array("get", "MAPCOLOR7"),
									u64(1),
									"#fbb4ae",
									u64(2),
									"#b3cde3",
									u64(3),
									"#ccebc5",
									u64(4),
									"#decbe4",
									u64(5),
									"#fed9a6",
									u64(6),
									"#ffffcc",
									u64(7),
									"#e5d8bd",
									"#f2f2f2",
								),
							},
						),
					},
				),
				serde_json.json_object(
					{"id", "borders"},
					{"type", "line"},
					{"source", "countries"},
					{"paint", serde_json.json_object({"line-color", "#7f7f7f"}, {"line-width", f64(0.5)})},
				),
			),
		},
	)
	defer serde_json.value_destroy(&value)
	return serde_json.to_string(value)
}

// The manifest's description of a tile set: its archive, and the area a camera
// can center on and see only tiles of the set. Ends the program for a set the
// manifest doesn't name. Borrowed: valid for the process.
@(require_results)
snapshot_tile_set :: proc(self: ^Snapshot, tiles: Tiles) -> ^Tile_Set {
	set, ok := mln_style.sorted_map_index(&self.manifest.tile_sets, tiles_name(tiles))
	ensure(ok, "no entry found for key") // lint: panic (`manifest_current` names each set)
	return set
}

// The center of the area of `tiles`. Ends the program if it is no coordinate.
@(require_results)
snapshot_area_center :: proc(self: ^Snapshot, tiles: Tiles) -> mln_style.Lat_Lng {
	area := snapshot_tile_set(self, tiles).area
	west, south, east, north := expand_values(area)
	return lat_lng(support.midpoint(south, north), support.midpoint(west, east))
}

// The earthquakes' GeoJSON in the snapshot.
EARTHQUAKES :: "geojson/earthquakes-2026-10.geojson"

// Natural Earth's countries at 1:10m, as GeoJSON in the snapshot.
COUNTRIES :: "geojson/ne_10m_admin_0_countries.geojson"

// Inserts `layers` into `style` below its first symbol layer. Fails when the
// style has no list of layers. Takes ownership of the values of `layers`, which
// come from `style`'s allocator, `allocator`, also when it fails.
@(private = "file", require_results)
insert_below_labels :: proc(
	style: ^serde_json.Value,
	layers: []serde_json.Value,
	allocator := context.allocator,
) -> Maybe(string) {
	all, err := style_layers(style, allocator)
	if err != nil {
		support.destroy_all(layers[:], serde_json.value_destroy, allocator)
		return err
	}
	labels := len(all)
	for layer, i in all {
		if type, ok := serde_json.value_index(layer, "type").(string); ok && type == "symbol" {
			labels = i
			break
		}
	}
	inject_at(all, labels, ..layers)
	return nil
}

// Reads a style. Returns memory from `allocator`; the error text lives in temp
// memory.
@(private = "file", require_results)
style_from_slice :: proc(text: []u8, allocator: runtime.Allocator) -> (style: serde_json.Value, err: Maybe(string)) {
	value, json_err := serde_json.from_slice(text, allocator)
	if json_err != nil {
		// The error as serde_json's `Debug` prints it: the code's text, then
		// the position.
		code := json_err^
		code.line, code.column = 0, 0
		message := strings.builder_make(context.temp_allocator)
		serde_json.error_format(&message, serde_json.Error(&code))
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "the style is JSON: Error(")
		support.write_rust_debug_str(&b, strings.to_string(message))
		fmt.sbprintf(&b, ", line: %d, column: %d)", json_err.line, json_err.column)
		return nil, strings.to_string(b)
	}
	return value, nil
}

// Sets the member that `keys` leads to, through objects, which it adds where
// they are missing. Fails for a member of what is no object. Takes ownership of
// `value`, which comes from `style`'s allocator, `allocator`, also when it
// fails.
@(private = "file", require_results)
style_set :: proc(
	style: ^serde_json.Value,
	keys: []string,
	value: serde_json.Value,
	allocator := context.allocator,
) -> Maybe(string) {
	member := style
	for key in keys {
		err: Maybe(string)
		if member, err = index_or_insert(member, key, allocator); err != nil {
			value := value
			serde_json.value_destroy(&value, allocator)
			return err
		}
	}
	serde_json.value_destroy(member, allocator)
	member^ = value
	return nil
}

// The layers of `style`. Fails if they are no array. `allocator` is that of
// `style`. Borrowed: valid until the style changes.
@(private = "file", require_results)
style_layers :: proc(
	style: ^serde_json.Value,
	allocator := context.allocator,
) -> (
	layers: ^serde_json.Array,
	err: Maybe(string),
) {
	member := index_or_insert(style, "layers", allocator) or_return
	array, ok := &member.(serde_json.Array)
	if !ok {
		return nil, "a style's layers"
	}
	return array, nil
}

// The member `key` of an object, a null member added where it has none; null
// becomes an empty object. Fails for another kind of value. What it adds comes
// from `value`'s allocator, `allocator`; the error text lives in temp memory.
// Borrowed: valid until the object changes.
@(private = "file", require_results)
index_or_insert :: proc(
	value: ^serde_json.Value,
	key: string,
	allocator: runtime.Allocator,
) -> (
	member: ^serde_json.Value,
	err: Maybe(string),
) {
	kind: string
	switch _ in value {
	case nil:
		value^ = serde_json.object_make(allocator)
	case serde_json.Object:
	case bool:
		kind = "boolean"
	case u64, i64, f64:
		kind = "number"
	case string:
		kind = "string"
	case serde_json.Array:
		kind = "array"
	}
	object, ok := &value.(serde_json.Object)
	if !ok {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "cannot access key ")
		support.write_rust_debug_str(&b, key)
		strings.write_string(&b, " in JSON ")
		strings.write_string(&b, kind)
		return nil, strings.to_string(b)
	}
	return serde_json.object_entry_or_insert(object, strings.clone(key, allocator), nil), nil
}
