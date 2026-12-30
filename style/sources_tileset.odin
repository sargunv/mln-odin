package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Vector, raster and raster-dem sources: tiles from a tileset that the
// style lists, that the TileJSON at the source's URL gives, or both, the
// style's members winning. One generic type registers as all three.

// Which of the tileset source types a `Tileset_Source_Type` is. Each kind has a
// `<kind>_info($T)` marked `// impl(TilesetKind)`, which derive_gen gathers
// into the group `tileset_kind_info`.

Vector_Kind :: struct {}
Raster_Kind :: struct {}
Raster_Dem_Kind :: struct {}

// The kinds' infos, as constants, which the type tables' initializers need.
@(private = "file")
VECTOR_KIND_INFO :: Source_Type_Info {
	name       = "vector",
	layer_kind = .Geometry,
	from_json  = true,
}

@(private = "file")
RASTER_KIND_INFO :: Source_Type_Info {
	name       = "raster",
	layer_kind = .Raster,
	from_json  = true,
}

@(private = "file")
RASTER_DEM_KIND_INFO :: Source_Type_Info {
	name       = "raster-dem",
	layer_kind = .Raster_Dem,
	from_json  = true,
}

// impl(TilesetKind)
vector_kind_info :: proc($T: typeid) -> Source_Type_Info where T == Vector_Kind {
	return VECTOR_KIND_INFO
}

// impl(TilesetKind)
raster_kind_info :: proc($T: typeid) -> Source_Type_Info where T == Raster_Kind {
	return RASTER_KIND_INFO
}

// impl(TilesetKind)
raster_dem_kind_info :: proc($T: typeid) -> Source_Type_Info where T == Raster_Dem_Kind {
	return RASTER_DEM_KIND_INFO
}

// A source type whose tiles a tileset lists.
//
// Never a value: `Source_Data(Tileset_Source_Type(K))` reads the type of its
// field. No field holds a `K`, which tells the three tileset source types
// apart: `source_data_recover` of one doesn't find another's data.
Tileset_Source_Type :: struct($K: typeid) {
	options: Tileset_Source_Options,
}

Vector_Source_Type :: Tileset_Source_Type(Vector_Kind)
Raster_Source_Type :: Tileset_Source_Type(Raster_Kind)
Raster_Dem_Source_Type :: Tileset_Source_Type(Raster_Dem_Kind)

// A tileset source's options.
//
// Free one with `tileset_source_options_destroy`.
Tileset_Source_Options :: struct {
	// The URL of the source's TileJSON.
	url:        Maybe(string), // Owned.
	// The style's tileset members, which win over those of the TileJSON at
	// `url`.
	tileset:    Partial_Tileset, // Owned.
	// The size of the source's tiles, in pixels.
	tile_size:  u16,
	// A vector source's `promoteId`: the properties whose values are its
	// features' ids.
	promote_id: ^Shared_Promote_Id, // Strong; nil for none.
	allocator:  runtime.Allocator,
}

// The copy shares the promoted id. Returns memory from `allocator`; free it
// with `tileset_source_options_destroy`.
@(require_results)
tileset_source_options_clone :: proc(
	self: ^Tileset_Source_Options,
	allocator := context.allocator,
) -> Tileset_Source_Options {
	options := Tileset_Source_Options {
		tileset    = partial_tileset_clone(&self.tileset, allocator),
		tile_size  = self.tile_size,
		promote_id = support.arc_clone(self.promote_id),
		allocator  = allocator,
	}
	if url, ok := self.url.?; ok {
		options.url = strings.clone(url, allocator)
	}
	return options
}

tileset_source_options_destroy :: proc(self: ^Tileset_Source_Options) {
	if url, ok := self.url.?; ok {
		delete(url, self.allocator)
	}
	partial_tileset_destroy(&self.tileset)
	support.arc_release(self.promote_id)
	self^ = {}
}

// Compares the promoted ids by value.
@(require_results)
tileset_source_options_equal :: proc(a, b: ^Tileset_Source_Options) -> bool {
	if a.url != b.url || !partial_tileset_equal(&a.tileset, &b.tileset) || a.tile_size != b.tile_size {
		return false
	}
	if a.promote_id == nil || b.promote_id == nil {
		return a.promote_id == b.promote_id
	}
	return promote_id_equal(&a.promote_id.promote_id, &b.promote_id.promote_id)
}

// A vector source's `promoteId`: the property whose value is each feature's
// id, in place of the id the tile gives it. A feature without the property
// has no id.
//
// Owns its strings, all from one allocator. Free it with `promote_id_destroy`.
// derive(Wire)
Promote_Id :: union #no_nil {
	// The property of every source layer's features.
	string,
	Promote_Id_By_Layer,
}

// The property of each source layer's features, by source layer. The features
// of a source layer it doesn't name keep their ids.
Promote_Id_By_Layer :: distinct Sorted_Map(string, string)

// A `Promote_Id` shared by refcount. The last `support.arc_release` destroys
// the promoted id, with the block's allocator.
Shared_Promote_Id :: struct {
	using arc:  support.Arc,
	promote_id: Promote_Id, // Owned.
}

// Returns memory from `allocator`; free it with `promote_id_destroy`.
@(require_results)
promote_id_clone :: proc(self: ^Promote_Id, allocator := context.allocator) -> Promote_Id {
	switch &v in self {
	case string:
		return strings.clone(v, allocator)
	case Promote_Id_By_Layer:
		properties := sorted_map_clone(
			(^Sorted_Map(string, string))(&v),
			value_object_clone_key,
			value_object_clone_key,
			allocator,
		)
		// A map read from the wire frees nothing it holds.
		properties.destroy_k = value_object_destroy_key
		properties.destroy_v = value_object_destroy_key
		return Promote_Id_By_Layer(properties)
	}
	return {}
}

// Frees the strings, which came from `allocator`, and leaves the empty property
// name.
promote_id_destroy :: proc(self: ^Promote_Id, allocator := context.allocator) {
	switch &v in self {
	case string:
		delete(v, allocator)
	case Promote_Id_By_Layer:
		// The promoted id owns its map's keys and values, also those of a map
		// that has no destroy procs, as one read from the wire.
		v.destroy_k = value_object_destroy_key
		v.destroy_v = value_object_destroy_key
		sorted_map_destroy((^Sorted_Map(string, string))(&v), allocator)
	}
	self^ = string("")
}

@(require_results)
promote_id_equal :: proc(a, b: ^Promote_Id) -> bool {
	switch &x in a {
	case string:
		y, ok := b.(string)
		return ok && x == y
	case Promote_Id_By_Layer:
		y, ok := &b.(Promote_Id_By_Layer)
		return ok && sorted_map_equal((^Sorted_Map(string, string))(&x), (^Sorted_Map(string, string))(y))
	}
	return false
}

// The property whose value is the id of `source_layer`'s features; nil
// where they keep their ids. Borrowed: valid while `self` lives.
@(require_results)
promote_id_property :: proc(self: ^Promote_Id, source_layer: string) -> Maybe(string) {
	switch &v in self {
	case string:
		return v
	case Promote_Id_By_Layer:
		if property, ok := sorted_map_get((^Sorted_Map(string, string))(&v), source_layer); ok {
			return property^
		}
	}
	return nil
}

// `value`, a property name or an object of each source layer's. Returns
// memory from `allocator`; free it with `promote_id_destroy`.
@(private = "file")
promote_id_convert :: proc(value: ^Convertible, allocator := context.allocator) -> (promote_id: Promote_Id, ok: bool) {
	if !convertible_is_object(value) {
		return convertible_to_string(value, allocator)
	}
	properties := sorted_map_make(
		string,
		string,
		value_object_destroy_key,
		value_object_destroy_key,
		allocator = allocator,
	)
	defer if !ok {
		sorted_map_destroy(&properties)
	}
	members := convertible_members(value)
	for layer, property in convertible_members_next(&members) {
		text := convertible_to_string(property, allocator) or_return
		if replaced, repeated := sorted_map_insert(&properties, strings.clone(layer, allocator), text); repeated {
			delete(replaced, allocator)
		}
	}
	return Promote_Id_By_Layer(properties), true
}

// The tileset the style lists, for a source without a URL. Returns memory
// from `allocator`; free it with `tileset_destroy`.
@(require_results)
tileset_source_options_inline_tileset :: proc(
	self: ^Tileset_Source_Options,
	allocator := context.allocator,
) -> (
	tileset: Tileset,
	ok: bool,
) {
	if self.url != nil {
		return {}, false
	}
	return tileset_from_partial_tileset(partial_tileset_clone(&self.tileset, allocator)), true
}

// The source's tileset once `tilejson`, the TileJSON at its URL, loads:
// the style's members over the document's, for a source whose tiles
// are of the kind `tiles`. Returns memory from `allocator`; free it with
// `tileset_destroy`.
//
// Errors (in temp memory): when `tilejson` isn't a valid TileJSON, or
// neither it nor the style lists tiles.
tileset_source_options_tileset_with_tilejson :: proc(
	self: ^Tileset_Source_Options,
	tilejson: []u8,
	tiles: Source_Kind,
	allocator := context.allocator,
) -> (
	tileset: Tileset,
	err: Maybe(string),
) {
	if utf8_err, ok := support.utf8_validate(tilejson); !ok {
		return {}, support.utf8_error_text(utf8_err)
	}
	value, json_err := serde_json.from_str(string(tilejson), allocator)
	if json_err != nil {
		return {}, serde_json.error_text(json_err)
	}
	defer serde_json.value_destroy(&value, allocator)
	convertible := convertible_from_t(&value)
	document := convert_tileset(&convertible, tiles, allocator) or_return
	partial := partial_tileset_or(partial_tileset_clone(&self.tileset, allocator), document)
	if partial.tiles == nil {
		partial_tileset_destroy(&partial)
		return {}, "source must have tiles"
	}
	return tileset_from_partial_tileset(partial), nil
}

// The options of a raster, raster-dem or vector source, whose tiles are of
// the kind `tiles`, from its style JSON: the TileJSON at its `url`, its own
// TileJSON members, or both. Returns memory from `allocator`; free it with
// `tileset_source_options_destroy`. Errors (in temp memory): why the JSON
// isn't a source's.
@(private = "file")
convert_options :: proc(
	value: ^Convertible,
	tiles: Source_Kind,
	allocator := context.allocator,
) -> (
	options: Tileset_Source_Options,
	err: Maybe(string),
) {
	url: Maybe(string)
	tileset: Partial_Tileset
	defer if err != nil {
		if text, ok := url.?; ok {
			delete(text, allocator)
		}
		partial_tileset_destroy(&tileset)
	}
	url = optional_member(value, "url", convertible_to_string, allocator) or_return
	tileset = convert_tileset(value, tiles, allocator) or_return
	if url == nil && tileset.tiles == nil {
		return {}, "source must have a url or tiles"
	}
	given_tile_size := optional_member(
		value,
		"tileSize",
		proc(member: ^Convertible, tiles: Source_Kind) -> (size: u16, ok: bool) {
			minimum := f32(0.0) if tiles == .Geometry else f32(1.0)
			number := convertible_to_number(member) or_return
			if !(number >= minimum && number <= f32(max(u16))) {
				return 0, false
			}
			return support.saturating_cast(u16, number), true
		},
		tiles,
	) or_return
	// A vector source's tiles are always the default size.
	tile_size := TILE_SIZE_I if tiles == .Geometry else given_tile_size.? or_else TILE_SIZE_I
	promote_id: ^Shared_Promote_Id
	if tiles == .Geometry {
		converted := optional_member(value, "promoteId", promote_id_convert, allocator) or_return
		if promoted, ok := converted.?; ok {
			promote_id = support.arc_create(Shared_Promote_Id{promote_id = promoted}, proc(self: ^Shared_Promote_Id) {
					promote_id_destroy(&self.promote_id, self.allocator)
				}, allocator)
		}
	}
	return Tileset_Source_Options {
			url = url,
			tileset = tileset,
			tile_size = tile_size,
			promote_id = promote_id,
			allocator = allocator,
		},
		nil
}

// The style half of `Tileset_Source_Type(K)`, one table per `K`, which the
// group `style_source_type_vtable` finds. Borrowed: the table lives for the
// process.
// impl(StyleSourceType)
@(private)
tileset_source_type_vtable :: proc($T: typeid/Tileset_Source_Type($K)) -> ^Style_Source_Type_VTable(T) {
	#assert(K == Vector_Kind || K == Raster_Kind || K == Raster_Dem_Kind)
	INFO ::
		VECTOR_KIND_INFO when K == Vector_Kind else RASTER_KIND_INFO when K == Raster_Kind else RASTER_DEM_KIND_INFO
	@(static, rodata)
	vtable := Style_Source_Type_VTable(T) {
		info = INFO,
		from_json = proc(
			value: ^Convertible,
			functions: ^Functions,
			error: ^Convertible_Error,
			allocator: runtime.Allocator,
		) -> (
			data: Source_Data(T),
			ok: bool,
		) {
			return tileset_source_type_from_json(K, value, functions, error, allocator)
		},
		serialize = proc(options: ^Tileset_Source_Options, out: ^Json_Object) {
			tileset_source_type_serialize(K, options, out)
		},
		clone_options = tileset_source_options_clone,
		destroy_options = tileset_source_options_destroy,
	}
	return &vtable
}

@(private = "file")
tileset_source_type_from_json :: proc(
	$K: typeid,
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator: runtime.Allocator,
) -> (
	data: Source_Data(Tileset_Source_Type(K)),
	ok: bool,
) {
	options, err := convert_options(value, tileset_kind_info(K).layer_kind, allocator)
	if message, failed := err.?; failed {
		convertible_error_set(error, message)
		return {}, false
	}
	return Source_Data(Tileset_Source_Type(K)){options = options}, true
}

@(private = "file")
tileset_source_type_serialize :: proc($K: typeid, options: ^Tileset_Source_Options, out: ^Json_Object) {
	allocator := out.allocator
	layer_kind := tileset_kind_info(K).layer_kind
	tileset := &options.tileset
	if url, ok := options.url.?; ok {
		json_object_put(out, "url", serde_json.value_from_str(url, allocator))
	}
	if tiles, ok := tileset.tiles.?; ok {
		array := make(serde_json.Array, 0, len(tiles), allocator)
		for tile in tiles {
			append(&array, serde_json.value_from_str(tile, allocator))
		}
		json_object_put(out, "tiles", array)
	}
	if zoom, ok := tileset.min_zoom.?; ok {
		json_object_put(out, "minzoom", u64(zoom))
	}
	if zoom, ok := tileset.max_zoom.?; ok {
		json_object_put(out, "maxzoom", u64(zoom))
	}
	if attribution, ok := tileset.attribution.?; ok {
		json_object_put(out, "attribution", serde_json.value_from_str(attribution, allocator))
	}
	if scheme, ok := tileset.scheme.?; ok {
		name := "xyz" if scheme == .Xyz else "tms"
		json_object_put(out, "scheme", serde_json.value_from_str(name, allocator))
	}
	if bounds, ok := &tileset.bounds.?; ok {
		southwest, northeast := bounds.sw, bounds.ne
		edges := serde_json.json_array(
			serde_json.value_from_f64(southwest.lon),
			serde_json.value_from_f64(southwest.lat),
			serde_json.value_from_f64(northeast.lon),
			serde_json.value_from_f64(northeast.lat),
			allocator = allocator,
		)
		json_object_put(out, "bounds", edges)
	}
	if sparse, ok := tileset.sparse.?; ok && layer_kind == .Geometry {
		json_object_put(out, "sparse", sparse)
	}
	if encoding, ok := tileset.vector_encoding.?; ok {
		name := "mvt" if encoding == .Mapbox else "mlt"
		json_object_put(out, "encoding", serde_json.value_from_str(name, allocator))
	}
	if encoding, ok := tileset.raster_encoding.?; ok {
		switch custom in encoding {
		case Raster_Encoding_Mapbox:
			json_object_put(out, "encoding", serde_json.value_from_str("mapbox", allocator))
		case Raster_Encoding_Terrarium:
			json_object_put(out, "encoding", serde_json.value_from_str("terrarium", allocator))
		case Raster_Encoding_Custom:
			json_object_put(out, "encoding", serde_json.value_from_str("custom", allocator))
			json_object_put(out, "redFactor", shortest(custom.red_factor))
			json_object_put(out, "greenFactor", shortest(custom.green_factor))
			json_object_put(out, "blueFactor", shortest(custom.blue_factor))
			json_object_put(out, "baseShift", shortest(custom.base_shift))
		}
	}
	// A vector source's tiles are always the default size.
	if layer_kind != .Geometry {
		json_object_put(out, "tileSize", u64(options.tile_size))
	}
	if options.promote_id != nil {
		switch &promote_id in options.promote_id.promote_id {
		case string:
			json_object_put(out, "promoteId", serde_json.value_from_str(promote_id, allocator))
		case Promote_Id_By_Layer:
			properties := serde_json.object_make(allocator)
			it := sorted_map_iter((^Sorted_Map(string, string))(&promote_id))
			for layer, property in sorted_map_iter_next(&it) {
				json_object_put(&properties, layer, serde_json.value_from_str(property^, allocator))
			}
			json_object_put(out, "promoteId", properties)
		}
	}
}

// `value` as the shortest decimal that reads back as it, rather than as
// the `f64` that holds it exactly.
@(private = "file")
shortest :: proc(value: f32) -> serde_json.Value {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f32(&b, value)
	parsed, ok := support.parse_f64(strings.to_string(b))
	if !ok {
		return nil
	}
	return serde_json.value_from_f64(parsed)
}

// Copies `id`; takes ownership of `url` and `tileset`, which must come from
// `allocator`. Returns memory from `allocator`; free it with
// `source_destroy`.
@(private = "file")
tileset_source :: proc(
	$K: typeid,
	id: string,
	url: Maybe(string),
	tileset: Partial_Tileset,
	tile_size: u16,
	allocator := context.allocator,
) -> Source {
	options := Tileset_Source_Options {
		url       = url,
		tileset   = tileset,
		tile_size = tile_size,
		allocator = allocator,
	}
	return source_make(id, Source_Data(Tileset_Source_Type(K)){options = options}, allocator)
}

// A vector source: the TileJSON at `url`, the members of `tileset`, or
// both, `tileset`'s winning. Copies `id`; takes ownership of `url` and
// `tileset`, which must come from `allocator`. Returns memory from
// `allocator`; free it with `source_destroy`.
@(require_results)
tileset_vector_source :: proc(
	id: string,
	url: Maybe(string),
	tileset: Partial_Tileset,
	allocator := context.allocator,
) -> Source {
	return tileset_source(Vector_Kind, id, url, tileset, TILE_SIZE_I, allocator)
}

// A raster source of tiles `tile_size` pixels wide, as
// `tileset_vector_source`.
@(require_results)
raster_source :: proc(
	id: string,
	url: Maybe(string),
	tileset: Partial_Tileset,
	tile_size: u16,
	allocator := context.allocator,
) -> Source {
	return tileset_source(Raster_Kind, id, url, tileset, tile_size, allocator)
}

// A raster-dem source of tiles `tile_size` pixels wide, as
// `tileset_vector_source`.
@(require_results)
raster_dem_source :: proc(
	id: string,
	url: Maybe(string),
	tileset: Partial_Tileset,
	tile_size: u16,
	allocator := context.allocator,
) -> Source {
	return tileset_source(Raster_Dem_Kind, id, url, tileset, tile_size, allocator)
}
