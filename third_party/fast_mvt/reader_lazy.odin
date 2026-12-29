// Package fast_mvt reads Mapbox Vector Tiles. It follows the fast-mvt crate
// 0.8.1 (MIT OR Apache-2.0) and does not write tiles.
//
// `Mvt_Lazy_Reader` decodes a tile only as far as it is read: it finds the
// layers without decoding them, `Mvt_Lazy_Layer` decodes one layer's keys and
// values and finds its features, and `Mvt_Lazy_Feature` checks a feature's tags
// and geometry commands, which are decoded from the tile's bytes as they are
// iterated. Reading allocates only each decoded layer's tables, so it suits a
// reader that reads some layers, or each feature once.
//
// `Mvt_Reader` decodes everything up front, decodes geometries, and converts to
// an owned `Mvt_Tile`.
//
// Every string and slice the readers return borrows the tile's bytes, which
// must outlive them.
package mln_third_party_fast_mvt

import "base:intrinsics"
import "base:runtime"
import "core:strings"

import "mln:support"
import buffa "mln:third_party/buffa"
import geo_types "mln:third_party/geo_types"

// A tile whose layers are found, but not decoded.
//
// The zero value is the empty reader. Free it with `mvt_lazy_reader_destroy`.
Mvt_Lazy_Reader :: struct {
	layers: [dynamic]Mvt_Lazy_Layer_Entry, // Owned.
}

// A layer of an `Mvt_Lazy_Reader`: its name, and its message's bytes.
Mvt_Lazy_Layer_Entry :: struct {
	name: string, // Borrowed: valid until the tile's bytes are freed.
	data: []u8, // Borrowed: valid until the tile's bytes are freed.
}

// Finds the layers of the tile `data`, and their names.
//
// Errors: the tile isn't a valid protobuf message, a layer isn't, or a layer
// has no name.
//
// Returns memory from `allocator`; free with `mvt_lazy_reader_destroy`.
mvt_lazy_reader_make :: proc(data: []u8, allocator := context.allocator) -> (reader: Mvt_Lazy_Reader, err: Mvt_Error) {
	layers := make([dynamic]Mvt_Lazy_Layer_Entry, allocator)
	defer if err != nil {
		delete(layers)
	}
	buf := data
	for len(buf) != 0 {
		tag, tag_err := buffa.tag_decode(&buf)
		mvt_error_from_decode_error(tag_err) or_return
		if tag.field_number != 3 {
			mvt_error_from_decode_error(buffa.skip_field(tag, &buf)) or_return
			continue
		}
		mvt_error_from_decode_error(buffa.check_wire_type(tag, .Length_Delimited)) or_return
		layer, layer_err := buffa.borrow_bytes(&buf)
		mvt_error_from_decode_error(layer_err) or_return
		name, name_err := layer_name(layer)
		mvt_error_from_decode_error(name_err) or_return
		if len(name) == 0 {
			return {}, Mvt_Error_Missing_Layer_Name{}
		}
		append(&layers, Mvt_Lazy_Layer_Entry{name = name, data = layer})
	}
	return {layers = layers}, nil
}

// Frees the reader's layer list.
mvt_lazy_reader_destroy :: proc(r: ^Mvt_Lazy_Reader) {
	delete(r.layers)
	r^ = {}
}

// The last name of a layer message, empty when it has none.
@(private = "file")
layer_name :: proc(buf: []u8) -> (name: string, err: buffa.Decode_Error) {
	buf := buf
	for len(buf) != 0 {
		tag := buffa.tag_decode(&buf) or_return
		if tag.field_number == 1 {
			buffa.check_wire_type(tag, .Length_Delimited) or_return
			name = buffa.borrow_str(&buf) or_return
		} else {
			buffa.skip_field(tag, &buf) or_return
		}
	}
	return name, nil
}

// Decodes the layer, as `mvt_lazy_layer_decode` does.
mvt_lazy_layer_entry_decode :: proc(
	entry: Mvt_Lazy_Layer_Entry,
	allocator := context.allocator,
) -> (
	layer: Mvt_Lazy_Layer,
	err: Mvt_Error,
) {
	return mvt_lazy_layer_decode(entry.data, allocator)
}

// A layer whose keys and values are decoded, and whose features are found but
// not decoded.
//
// Its features point at it: it must not move while one lives. Free it with
// `mvt_lazy_layer_destroy`.
Mvt_Lazy_Layer :: struct {
	name:     string, // Borrowed: valid until the tile's bytes are freed.
	version:  u32,
	extent:   Maybe(u32),
	keys:     [dynamic]string, // Owned; each key borrowed: valid until the tile's bytes are freed.
	values:   [dynamic]Mvt_Value_Ref, // Owned.
	features: [dynamic][]u8, // Owned; each feature borrowed: valid until the tile's bytes are freed.
}

// Decodes a layer message: the bytes of a tile's layer field, without
// its tag and length.
//
// Errors: the layer isn't a valid protobuf message, has no name, or has a
// version other than 1, 2 or 3.
//
// Returns memory from `allocator`; free with `mvt_lazy_layer_destroy`.
mvt_lazy_layer_decode :: proc(data: []u8, allocator := context.allocator) -> (layer: Mvt_Lazy_Layer, err: Mvt_Error) {
	add_item :: proc(item: Layer_Item, layer: ^Mvt_Lazy_Layer) -> buffa.Decode_Error {
		switch v in item {
		case []u8:
			append(&layer.features, v)
		case string:
			append(&layer.keys, v)
		case Mvt_Value_Ref:
			append(&layer.values, v)
		}
		return nil
	}

	decoded := Mvt_Lazy_Layer {
		keys     = make([dynamic]string, allocator),
		values   = make([dynamic]Mvt_Value_Ref, allocator),
		features = make([dynamic][]u8, allocator),
	}
	defer if err != nil {
		mvt_lazy_layer_destroy(&decoded)
	}
	header, header_err := read_layer(data, add_item, &decoded)
	mvt_error_from_decode_error(header_err) or_return
	layer_header_check(header) or_return
	decoded.name = header.name
	decoded.version = header.version
	decoded.extent = header.extent
	return decoded, nil
}

// Whether the layer has a name and a version that the readers know.
@(private = "file")
layer_header_check :: proc(header: Layer_Header) -> Mvt_Error {
	if len(header.name) == 0 {
		return Mvt_Error_Missing_Layer_Name{}
	}
	if header.version < 1 || header.version > 3 {
		return Mvt_Error_Unsupported_Version {
			layer = strings.clone(header.name, context.temp_allocator),
			version = header.version,
		}
	}
	return nil
}

// Frees the layer's tables.
mvt_lazy_layer_destroy :: proc(l: ^Mvt_Lazy_Layer) {
	delete(l.keys)
	delete(l.values)
	delete(l.features)
	l^ = {}
}

@(require_results)
mvt_lazy_layer_extent :: proc(l: ^Mvt_Lazy_Layer) -> u32 {
	return l.extent.? or_else DEFAULT_EXTENT
}

@(require_results)
mvt_lazy_layer_feature_count :: proc(l: ^Mvt_Lazy_Layer) -> int {
	return len(l.features)
}

// Decodes the feature at `index`, `ok = false` past the end.
//
// The feature returned without an error is memory from `allocator`; free it
// with `mvt_lazy_feature_destroy`.
@(require_results)
mvt_lazy_layer_feature :: proc(
	l: ^Mvt_Lazy_Layer,
	index: int,
	allocator := context.allocator,
) -> (
	feature: Mvt_Lazy_Feature,
	err: Mvt_Error,
	ok: bool,
) {
	if index < 0 || index >= len(l.features) {
		return {}, nil, false
	}
	feature, err = mvt_lazy_feature_decode(l, l.features[index], allocator)
	return feature, err, true
}

// A cursor over a layer's features. Read it with
// `mvt_lazy_layer_features_next`.
Mvt_Lazy_Layer_Features_Iter :: struct {
	layer:     ^Mvt_Lazy_Layer, // Borrowed: valid until the layer is destroyed.
	index:     int,
	allocator: runtime.Allocator,
}

// Decodes each feature as the cursor reaches it, with memory from
// `allocator`.
mvt_lazy_layer_features :: proc(l: ^Mvt_Lazy_Layer, allocator := context.allocator) -> Mvt_Lazy_Layer_Features_Iter {
	return {layer = l, allocator = allocator}
}

// The next feature, decoded, or the error decoding it; `ok = false` at the
// end. A feature returned without an error is memory from the cursor's
// allocator; free it with `mvt_lazy_feature_destroy`.
mvt_lazy_layer_features_next :: proc(
	it: ^Mvt_Lazy_Layer_Features_Iter,
) -> (
	feature: Mvt_Lazy_Feature,
	err: Mvt_Error,
	ok: bool,
) {
	if it.index >= len(it.layer.features) {
		return {}, nil, false
	}
	data := it.layer.features[it.index]
	it.index += 1
	feature, err = mvt_lazy_feature_decode(it.layer, data, it.allocator)
	return feature, err, true
}

// A feature of an `Mvt_Lazy_Layer`, whose tags and geometry commands are
// checked, and decoded as they are iterated.
//
// Free it with `mvt_lazy_feature_destroy`.
Mvt_Lazy_Feature :: struct {
	layer:  ^Mvt_Lazy_Layer, // Borrowed: valid until the layer is destroyed or moved.
	fields: Feature_Fields,
	// Packed fields written in several records, joined here; empty for nearly every feature.
	joined: [dynamic]u8, // Owned.
}

@(private = "file")
mvt_lazy_feature_decode :: proc(
	layer: ^Mvt_Lazy_Layer,
	data: []u8,
	allocator: runtime.Allocator,
) -> (
	feature: Mvt_Lazy_Feature,
	err: Mvt_Error,
) {
	joined := make([dynamic]u8, allocator)
	fields, fields_err := read_feature(data, &joined)
	if fields_err != nil {
		delete(joined)
		return {}, mvt_error_from_decode_error(fields_err)
	}
	return {layer = layer, fields = fields, joined = joined}, nil
}

// Frees the feature's joined fields.
mvt_lazy_feature_destroy :: proc(f: ^Mvt_Lazy_Feature) {
	delete(f.joined)
	f^ = {}
}

// The geometry type's value; `ok` is false for none or an unknown one.
@(require_results)
mvt_lazy_feature_geom_type_value :: proc(f: ^Mvt_Lazy_Feature) -> (geom_type: i32, ok: bool) {
	return i32(f.fields.geom_type.? or_return), true
}

@(require_results)
mvt_lazy_feature_has_properties :: proc(f: ^Mvt_Lazy_Feature) -> bool {
	return !packed_field_is_empty(f.fields.tags)
}

// The tags: key and value indices, alternating.
//
// The cursor borrows the feature: valid until it is destroyed or moved.
mvt_lazy_feature_tags :: proc(f: ^Mvt_Lazy_Feature) -> Packed_U32 {
	return packed_field_iter(f.fields.tags, f.joined[:])
}

// The cursor borrows the feature and its layer: valid until either is
// destroyed or moved.
@(require_results)
mvt_lazy_feature_properties :: proc(f: ^Mvt_Lazy_Feature) -> Mvt_Property_Iter {
	return {keys = f.layer.keys[:], values = f.layer.values[:], tags = packed_field_iter(f.fields.tags, f.joined[:])}
}

// The cursor borrows the feature: valid until it is destroyed or moved.
mvt_lazy_feature_geometry_commands :: proc(f: ^Mvt_Lazy_Feature) -> Packed_U32 {
	return packed_field_iter(f.fields.geometry, f.joined[:])
}

// ---------------------------------------------------------------------------
// The eager reader: tiles

// A tile read whole: every layer, feature, key and value found and checked up
// front, with every string and packed field borrowed from the tile.
//
// Its layers and features point into it: it must not move while one lives. Free
// it with `mvt_reader_destroy`.
Mvt_Reader :: distinct Tile_Data // Owned; borrows the tile's bytes: valid until they are freed.

// Reads the tile `data`.
//
// Errors: the tile isn't a valid protobuf message, holds more than the
// decoder's memory budget admits, or has a layer with no name or a version
// other than 1, 2 or 3.
//
// Returns memory from `allocator`; free it with `mvt_reader_destroy`.
mvt_reader_make :: proc(data: []u8, allocator := context.allocator) -> (reader: Mvt_Reader, err: Mvt_Error) {
	tile, decode_err := tile_data_decode(data, allocator)
	mvt_error_from_decode_error(decode_err) or_return
	defer if err != nil {
		tile_data_destroy(&tile)
	}
	for layer in tile.layers {
		layer_header_check({name = layer.name, version = layer.version, extent = layer.extent}) or_return
	}
	return Mvt_Reader(tile), nil
}

// Frees the reader's tables.
mvt_reader_destroy :: proc(r: ^Mvt_Reader) {
	tile_data_destroy((^Tile_Data)(r))
	r^ = {}
}

// Each layer, in tile order. Read it with `mvt_reader_layers_next`.
Mvt_Reader_Layers_Iter :: struct {
	tile:  ^Tile_Data, // Borrowed: valid until the reader is destroyed or moved.
	index: int,
}

mvt_reader_layers :: proc(r: ^Mvt_Reader) -> Mvt_Reader_Layers_Iter {
	return {tile = (^Tile_Data)(r)}
}

// The next layer; `ok = false` at the end.
mvt_reader_layers_next :: proc(it: ^Mvt_Reader_Layers_Iter) -> (layer: Mvt_Layer_Ref, ok: bool) {
	if it.index >= len(it.tile.layers) {
		return {}, false
	}
	layer = Mvt_Layer_Ref {
		tile  = it.tile,
		layer = &it.tile.layers[it.index],
	}
	it.index += 1
	return layer, true
}

// Converts every layer to an owned `Mvt_Layer`.
//
// Errors: a layer's extent is 0, or a feature's properties or geometry are
// malformed.
//
// Returns memory from `allocator`; free it with `mvt_tile_destroy`.
mvt_reader_to_tile :: proc(r: ^Mvt_Reader, allocator := context.allocator) -> (tile: Mvt_Tile, err: Mvt_Error) {
	layers := make([dynamic]Mvt_Layer, 0, len(r.layers), allocator)
	defer if err != nil {
		support.destroy_list(&layers, mvt_layer_destroy)
	}
	it := mvt_reader_layers(r)
	for layer in mvt_reader_layers_next(&it) {
		append(&layers, mvt_layer_ref_to_layer(layer, allocator) or_return)
	}
	return {layers = layers}, nil
}

// ---------------------------------------------------------------------------
// The eager reader: layers

// A layer of an `Mvt_Reader`: copy it freely.
Mvt_Layer_Ref :: struct {
	tile:  ^Tile_Data, // Borrowed: valid until the reader is destroyed or moved.
	layer: ^Layer_Data, // Borrowed: valid until the reader is destroyed or moved.
}

// The layer's extent, `DEFAULT_EXTENT` when it gives none.
@(require_results)
mvt_layer_ref_extent :: proc(l: Mvt_Layer_Ref) -> u32 {
	return l.layer.extent.? or_else DEFAULT_EXTENT
}

@(require_results)
mvt_layer_ref_feature_count :: proc(l: Mvt_Layer_Ref) -> int {
	return len(tile_data_features(l.tile, l.layer))
}

// The layer's keys; the slice borrows the reader, each key the tile's bytes.
@(require_results)
mvt_layer_ref_keys :: proc(l: Mvt_Layer_Ref) -> []string {
	return tile_data_keys(l.tile, l.layer)
}

// The layer's values; the slice borrows the reader, each string the tile's
// bytes.
@(require_results)
mvt_layer_ref_values :: proc(l: Mvt_Layer_Ref) -> []Mvt_Value_Ref {
	return tile_data_values(l.tile, l.layer)
}

// Each feature, in layer order. Read it with `mvt_layer_ref_features_next`.
Mvt_Layer_Ref_Features_Iter :: struct {
	layer: Mvt_Layer_Ref,
	index: int,
}

mvt_layer_ref_features :: proc(l: Mvt_Layer_Ref) -> Mvt_Layer_Ref_Features_Iter {
	return {layer = l}
}

// The next feature; `ok = false` at the end.
mvt_layer_ref_features_next :: proc(it: ^Mvt_Layer_Ref_Features_Iter) -> (feature: Mvt_Feature_Ref, ok: bool) {
	features := tile_data_features(it.layer.tile, it.layer.layer)
	if it.index >= len(features) {
		return {}, false
	}
	feature = Mvt_Feature_Ref {
		tile    = it.layer.tile,
		layer   = it.layer.layer,
		feature = &features[it.index],
	}
	it.index += 1
	return feature, true
}

// Converts the layer to an owned `Mvt_Layer`.
//
// Errors: the layer's extent is 0, or a feature's properties or geometry are
// malformed.
//
// Returns memory from `allocator`; free it with `mvt_layer_destroy`.
mvt_layer_ref_to_layer :: proc(
	l: Mvt_Layer_Ref,
	allocator := context.allocator,
) -> (
	layer: Mvt_Layer,
	err: Mvt_Error,
) {
	extent := mvt_layer_ref_extent(l)
	if extent == 0 {
		return {}, Mvt_Error_Invalid_Extent{}
	}
	features := make([dynamic]Mvt_Feature, 0, mvt_layer_ref_feature_count(l), allocator)
	defer if err != nil {
		support.destroy_list(&features, mvt_feature_destroy, allocator)
	}
	it := mvt_layer_ref_features(l)
	for feature in mvt_layer_ref_features_next(&it) {
		append(&features, mvt_feature_ref_to_feature(feature, allocator) or_return)
	}
	return {
			name = strings.clone(l.layer.name, allocator),
			extent = extent,
			features = features,
			allocator = allocator,
		},
		nil
}

// ---------------------------------------------------------------------------
// The eager reader: features

// A feature of an `Mvt_Layer_Ref`: copy it freely.
Mvt_Feature_Ref :: struct {
	tile:    ^Tile_Data, // Borrowed: valid until the reader is destroyed or moved.
	layer:   ^Layer_Data, // Borrowed: valid until the reader is destroyed or moved.
	feature: ^Feature_Data, // Borrowed: valid until the reader is destroyed or moved.
}

// The tags: key and value indices, alternating, decoded from the tile as
// they are iterated.
//
// The cursor borrows the reader: valid until it is destroyed or moved.
mvt_feature_ref_tags :: proc(f: Mvt_Feature_Ref) -> Packed_U32 {
	return tile_data_tags(f.tile, f.feature)
}

@(require_results)
mvt_feature_ref_has_properties :: proc(f: Mvt_Feature_Ref) -> bool {
	return feature_data_has_tags(f.feature)
}

// Each tag's key and value. The cursor borrows the reader: valid until it is
// destroyed or moved.
@(require_results)
mvt_feature_ref_properties :: proc(f: Mvt_Feature_Ref) -> Mvt_Property_Iter {
	return {
		keys = tile_data_keys(f.tile, f.layer),
		values = tile_data_values(f.tile, f.layer),
		tags = tile_data_tags(f.tile, f.feature),
	}
}

// Decodes the feature's geometry.
//
// Returns memory from `allocator`; free it with `geo_types.geometry_destroy`.
mvt_feature_ref_geometry :: proc(
	f: Mvt_Feature_Ref,
	allocator := context.allocator,
) -> (
	geometry: Mvt_Geometry,
	err: Mvt_Error,
) {
	return decode_geometry(f.feature.geom_type, tile_data_geometry(f.tile, f.feature), allocator)
}

// Converts the feature to an owned `Mvt_Feature`.
//
// Errors: a property's tag is malformed, or the geometry is.
//
// Returns memory from `allocator`; free it with `mvt_feature_destroy`.
mvt_feature_ref_to_feature :: proc(
	f: Mvt_Feature_Ref,
	allocator := context.allocator,
) -> (
	feature: Mvt_Feature,
	err: Mvt_Error,
) {
	properties := make(
		[dynamic]Mvt_Feature_Property,
		0,
		mvt_property_iter_len(mvt_feature_ref_properties(f)),
		allocator,
	)
	defer if err != nil {
		for &property in properties {
			delete(property.key, allocator)
			mvt_value_destroy(&property.value, allocator)
		}
		delete(properties)
	}
	it := mvt_feature_ref_properties(f)
	for {
		key, value, property_err := mvt_property_iter_next(&it) or_break
		if property_err != nil {
			return {}, property_err
		}
		append(&properties, Mvt_Feature_Property{strings.clone(key, allocator), mvt_value_ref_clone(value, allocator)})
	}
	geometry := mvt_feature_ref_geometry(f, allocator) or_return
	return {id = f.feature.id, geometry = geometry, properties = properties}, nil
}

// ---------------------------------------------------------------------------
// Geometry commands

@(private)
signed_area :: proc(coords: []Mvt_Coord) -> i64 {
	cross_product :: #force_inline proc(a, b: Mvt_Coord) -> i64 {
		return i64(a.x) * i64(b.y) - i64(a.y) * i64(b.x)
	}

	if len(coords) == 0 {
		return 0
	}
	first, rest := coords[0], coords[1:]
	prev := first
	area := i64(0)
	for coord in rest {
		area += cross_product(prev, coord)
		prev = coord
	}
	return area + cross_product(prev, first)
}

@(private)
Command :: enum {
	Move_To,
	Line_To,
	Close_Path,
}

// The command of the word `value`, and its count.
@(private)
command_decode :: proc(value: u32) -> (command: Command, count: int, err: Mvt_Error) {
	count = int(value >> 3)
	switch value & 0x7 {
	case 1:
		return .Move_To, count, nil
	case 2:
		return .Line_To, count, nil
	case 7:
		return .Close_Path, count, nil
	}
	return {}, 0, Mvt_Error_Invalid_Geometry{}
}

// ---------------------------------------------------------------------------
// The geometry decoder

// Decodes a geometry from its command stream, read in one pass as it is
// decoded.
//
// Returns memory from `allocator`; free it with `geo_types.geometry_destroy`.
@(private)
decode_geometry :: proc(
	geom_type: Maybe(Geom_Type),
	commands: Packed_U32,
	allocator := context.allocator,
) -> (
	geometry: Mvt_Geometry,
	err: Mvt_Error,
) {
	c := Commands {
		values = commands,
	}
	type := geom_type.? or_else .Unknown
	if commands_is_empty(&c) {
		#partial switch type {
		case .Point:
			return geo_types.Multi_Point(i32){make([dynamic]geo_types.Point(i32), allocator)}, nil
		case .Linestring:
			return geo_types.Multi_Line_String(i32){make([dynamic]Mvt_Line_String, allocator)}, nil
		case .Polygon:
			return geo_types.Multi_Polygon(i32){make([dynamic]geo_types.Polygon(i32), allocator)}, nil
		}
		return {}, Mvt_Error_Invalid_Geometry{}
	}
	#partial switch type {
	case .Point:
		return parse_points(&c, allocator)
	case .Linestring:
		return parse_linestrings(&c, allocator)
	case .Polygon:
		return parse_polygons(&c, allocator)
	}
	return {}, Mvt_Error_Invalid_Geometry{}
}

@(private)
saturating_add_delta :: proc(value: i32, delta: u32) -> i32 {
	v := i32(delta >> 1) ~ -i32(delta & 1)
	return intrinsics.saturating_add(value, v)
}

// A command stream being read, with the cursor its coordinates are relative
// to.
@(private)
Commands :: struct {
	// Cheap to copy, which is how the next command is looked at without
	// taking it.
	values: Packed_U32,
	cursor: Mvt_Coord,
}

@(private)
commands_is_empty :: proc(c_: ^Commands) -> bool {
	return c_.values.remaining == 0
}

// The count of the next command, which must be `expected`.
@(private)
commands_command :: proc(c_: ^Commands, expected: Command) -> (count: int, err: Mvt_Error) {
	value, ok := packed_u32_next(&c_.values)
	if !ok {
		return 0, Mvt_Error_Invalid_Geometry{}
	}
	command, n := command_decode(value) or_return
	if command != expected {
		return 0, Mvt_Error_Invalid_Geometry{}
	}
	return n, nil
}

// The count of a `Line_To` command if one is next, checked to be there, or
// else zero.
@(private)
commands_line_to :: proc(c_: ^Commands) -> (count: int, err: Mvt_Error) {
	ahead := c_.values
	value, ok := packed_u32_next(&ahead)
	if !ok {
		return 0, nil
	}
	command, n, decode_err := command_decode(value)
	if decode_err != nil || command != .Line_To {
		return 0, nil
	}
	c_.values = ahead
	commands_check_coords(c_, n) or_return
	return n, nil
}

// Fails unless `count` coordinates follow, before anything is allocated for
// them.
@(private)
commands_check_coords :: proc(c_: ^Commands, count: int) -> Mvt_Error {
	// A count has 29 bits, so that twice as many fit in an int.
	if 2 * count > c_.values.remaining {
		return Mvt_Error_Invalid_Geometry{}
	}
	return nil
}

@(private)
commands_coord :: proc(c_: ^Commands) -> (coord: Mvt_Coord, err: Mvt_Error) {
	dx, has_dx := packed_u32_next(&c_.values)
	dy, has_dy := packed_u32_next(&c_.values)
	if !has_dx || !has_dy {
		return {}, Mvt_Error_Invalid_Geometry{}
	}
	c_.cursor.x = saturating_add_delta(c_.cursor.x, dx)
	c_.cursor.y = saturating_add_delta(c_.cursor.y, dy)
	return c_.cursor, nil
}

// A `Move_To` and an optional `Line_To`, with room for `extra` more
// coordinates.
//
// Returns memory from `allocator`; free it with `geo_types.line_string_destroy`.
@(private)
commands_line :: proc(
	c_: ^Commands,
	extra: int,
	allocator := context.allocator,
) -> (
	line: Mvt_Line_String,
	err: Mvt_Error,
) {
	move_count := commands_command(c_, .Move_To) or_return
	if move_count == 0 {
		return {}, Mvt_Error_Invalid_Geometry{}
	}
	commands_check_coords(c_, move_count) or_return
	coords: [dynamic]Mvt_Coord
	defer if err != nil {
		delete(coords)
	}
	line_count: int
	if move_count == 1 {
		// The usual single `Move_To` coordinate is held until the `Line_To` count sizes the line.
		first := commands_coord(c_) or_return
		line_count = commands_line_to(c_) or_return
		coords = make([dynamic]Mvt_Coord, 0, 1 + line_count + extra, allocator)
		append(&coords, first)
	} else {
		coords = make([dynamic]Mvt_Coord, 0, move_count + extra, allocator)
		for _ in 0 ..< move_count {
			append(&coords, commands_coord(c_) or_return)
		}
		line_count = commands_line_to(c_) or_return
		reserve(&coords, len(coords) + line_count + extra)
	}
	for _ in 0 ..< line_count {
		append(&coords, commands_coord(c_) or_return)
	}
	return Mvt_Line_String{coords}, nil
}

// A closed ring, with its first coordinate repeated at the end, and its
// signed area.
//
// Returns memory from `allocator`; free it with `geo_types.line_string_destroy`.
@(private)
commands_ring :: proc(
	c_: ^Commands,
	allocator := context.allocator,
) -> (
	ring: Mvt_Line_String,
	area: i64,
	err: Mvt_Error,
) {
	// One spare slot, for the closing coordinate appended below.
	line := commands_line(c_, 1, allocator) or_return
	defer if err != nil {
		geo_types.line_string_destroy(&line)
	}
	if (commands_command(c_, .Close_Path) or_return) != 1 {
		return {}, 0, Mvt_Error_Invalid_Geometry{}
	}
	if len(line.coords) == 0 {
		return {}, 0, Mvt_Error_Invalid_Geometry{}
	}
	area = signed_area(line.coords[:])
	first := line.coords[0]
	append(&line.coords, first)
	return line, area, nil
}

@(private)
parse_points :: proc(c_: ^Commands, allocator: runtime.Allocator) -> (geometry: Mvt_Geometry, err: Mvt_Error) {
	points := make([dynamic]geo_types.Point(i32), allocator)
	defer if err != nil {
		delete(points)
	}
	for !commands_is_empty(c_) {
		count := commands_command(c_, .Move_To) or_return
		commands_check_coords(c_, count) or_return
		// A lone point, the most common case, needs no vector.
		if count == 1 && len(points) == 0 && c_.values.remaining == 2 {
			delete(points)
			points = nil
			return geo_types.Point(i32){commands_coord(c_) or_return}, nil
		}
		reserve(&points, len(points) + count)
		for _ in 0 ..< count {
			append(&points, geo_types.Point(i32){commands_coord(c_) or_return})
		}
	}
	switch len(points) {
	case 0:
		return {}, Mvt_Error_Invalid_Geometry{}
	case 1:
		point := pop(&points)
		delete(points)
		return point, nil
	case:
		return geo_types.Multi_Point(i32){points}, nil
	}
}

@(private)
parse_linestrings :: proc(c_: ^Commands, allocator: runtime.Allocator) -> (geometry: Mvt_Geometry, err: Mvt_Error) {
	first := commands_line(c_, 0, allocator) or_return
	// A single line, the most common case, is returned without collecting into a vector.
	if commands_is_empty(c_) {
		return first, nil
	}
	// The capacity a vector grows to on its first push anyway.
	lines := make([dynamic]Mvt_Line_String, 0, 4, allocator)
	append(&lines, first)
	defer if err != nil {
		multi := geo_types.Multi_Line_String(i32){lines}
		geo_types.multi_line_string_destroy(&multi)
	}
	for !commands_is_empty(c_) {
		append(&lines, commands_line(c_, 0, allocator) or_return)
	}
	return geo_types.Multi_Line_String(i32){lines}, nil
}

@(private)
parse_polygons :: proc(c_: ^Commands, allocator: runtime.Allocator) -> (geometry: Mvt_Geometry, err: Mvt_Error) {
	// The first ring is always an exterior, whatever its winding.
	exterior, _ := commands_ring(c_, allocator) or_return
	interiors := make([dynamic]Mvt_Line_String, allocator)
	// Only allocated once a second polygon starts, so a single polygon needs no vector.
	polygons := make([dynamic]geo_types.Polygon(i32), allocator)
	defer if err != nil {
		geo_types.line_string_destroy(&exterior)
		for &interior in interiors {
			geo_types.line_string_destroy(&interior)
		}
		delete(interiors)
		multi := geo_types.Multi_Polygon(i32){polygons}
		geo_types.multi_polygon_destroy(&multi)
	}
	for !commands_is_empty(c_) {
		ring, area := commands_ring(c_, allocator) or_return
		if area > 0 {
			append(&polygons, geo_types.polygon_make(exterior, interiors))
			exterior = ring
			interiors = make([dynamic]Mvt_Line_String, allocator)
		} else {
			append(&interiors, ring)
		}
	}
	last := geo_types.polygon_make(exterior, interiors)
	if len(polygons) == 0 {
		delete(polygons)
		return last, nil
	}
	append(&polygons, last)
	return geo_types.Multi_Polygon(i32){polygons}, nil
}
