#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// The options of the tileset source that the style JSON `json_` converts to, or
// why it doesn't convert (in temp memory). Any other source fails the test `t`.
// Free the options with `tileset_source_options_destroy`.
options :: proc(t: ^testing.T, json_: string) -> (result: Tileset_Source_Options, err: Maybe(string)) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	convertible := convertible_from_t(&value)
	registry := style_registry_with_builtins()
	source, ok := convert_source(&convertible, &error, "source", registry)
	support.arc_release(registry)
	if !ok {
		return {}, strings.clone(error.message, context.temp_allocator)
	}
	defer source_destroy(&source)
	found: Maybe(Tileset_Source_Options)
	if data := source_data_recover(Vector_Source_Type, &source); data != nil {
		found = tileset_source_options_clone(&data.options)
	} else if data := source_data_recover(Raster_Source_Type, &source); data != nil {
		found = tileset_source_options_clone(&data.options)
	} else if data := source_data_recover(Raster_Dem_Source_Type, &source); data != nil {
		found = tileset_source_options_clone(&data.options)
	}
	tileset_options, is_tileset := found.?
	if !is_tileset {
		testing.fail_now(t, "a tileset source")
	}
	return tileset_options, nil
}

// `strings` as an owned tile list, each string cloned.
tile_list :: proc(strs: ..string) -> [dynamic]string {
	tiles := make([dynamic]string, 0, len(strs))
	for s in strs {
		append(&tiles, strings.clone(s))
	}
	return tiles
}

@(test)
sources__tileset__tests__a_source_takes_a_url_tiles_or_both :: proc(t: ^testing.T) {
	testkit.begin(t)
	url :: "mbtiles://tiles"
	terrarium := Partial_Tileset {
		raster_encoding = Raster_Encoding(Raster_Encoding_Terrarium{}),
		max_zoom        = u8(16),
		allocator       = context.allocator,
	}
	Case :: struct {
		json:     string,
		expected: Tileset_Source_Options,
	}
	cases := [?]Case {
		{
			`{"type": "raster-dem", "url": "mbtiles://tiles", "encoding": "terrarium", "maxzoom": 16}`,
			Tileset_Source_Options {
				url = strings.clone(url),
				tileset = terrarium,
				tile_size = 512,
				promote_id = nil,
				allocator = context.allocator,
			},
		},
		{
			`{"type": "raster", "url": "mbtiles://tiles", "tileSize": 256, "minzoom": 2}`,
			Tileset_Source_Options {
				url = strings.clone(url),
				tileset = Partial_Tileset{min_zoom = u8(2), allocator = context.allocator},
				tile_size = 256,
				promote_id = nil,
				allocator = context.allocator,
			},
		},
		// A vector source's tiles are always the default size.
		{
			`{"type": "vector", "tiles": ["tiles"], "tileSize": 256, "sparse": true}`,
			Tileset_Source_Options {
				url = nil,
				tileset = Partial_Tileset{tiles = tile_list("tiles"), sparse = true, allocator = context.allocator},
				tile_size = 512,
				promote_id = nil,
				allocator = context.allocator,
			},
		},
		// Only a vector source reads promoteId and sparse.
		{
			`{"type": "raster", "url": "mbtiles://tiles", "promoteId": 1, "sparse": true}`,
			Tileset_Source_Options {
				url = strings.clone(url),
				tileset = Partial_Tileset{allocator = context.allocator},
				tile_size = 512,
				promote_id = nil,
				allocator = context.allocator,
			},
		},
		{
			`{"type": "raster-dem", "url": "mbtiles://tiles", "sparse": "yes"}`,
			Tileset_Source_Options {
				url = strings.clone(url),
				tileset = Partial_Tileset{allocator = context.allocator},
				tile_size = 512,
				promote_id = nil,
				allocator = context.allocator,
			},
		},
	}
	defer for &c in cases {
		tileset_source_options_destroy(&c.expected)
	}
	for &c in cases {
		converted, err := options(t, c.json)
		defer tileset_source_options_destroy(&converted)
		testing.expectf(
			t,
			err == nil && tileset_source_options_equal(&c.expected, &converted),
			"%s: %v, %v",
			c.json,
			err,
			converted,
		)
		// Only a source without a URL has its tileset before a TileJSON loads.
		if err != nil {
			testing.fail_now(t, c.json)
		}
		inline, has_inline := tileset_source_options_inline_tileset(&converted)
		defer if has_inline {
			tileset_destroy(&inline)
		}
		inline_lists_tiles := has_inline && len(inline.tiles) == 1 && inline.tiles[0] == "tiles"
		testing.expectf(t, (c.expected.url == nil) == inline_lists_tiles, "%s", c.json)
	}
}

@(test)
sources__tileset__tests__an_invalid_member_fails_the_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		json:  string,
		error: string,
	}
	cases := [?]Case {
		{`{"type": "raster-dem", "url": "u", "encoding": "terrarium", "maxzoom": "16"}`, "invalid maxzoom"},
		{`{"type": "raster-dem", "url": "u", "encoding": "terarium"}`, "invalid encoding"},
		{`{"type": "raster", "url": "u", "minzoom": "low"}`, "invalid minzoom"},
		{`{"type": "raster", "url": "u", "tileSize": -1}`, "invalid tileSize"},
		{`{"type": "raster", "url": "u", "tileSize": 0.5}`, "invalid tileSize"},
		{`{"type": "raster-dem", "url": "u", "tileSize": 0}`, "invalid tileSize"},
		{`{"type": "vector", "url": "u", "sparse": "yes"}`, "invalid sparse"},
		{`{"type": "vector", "url": "u", "promoteId": 1}`, "invalid promoteId"},
		{`{"type": "vector", "url": "u", "promoteId": {"roads": 1}}`, "invalid promoteId"},
		{`{"type": "vector", "url": 1}`, "invalid url"},
		{`{"type": "vector"}`, "source must have a url or tiles"},
	}
	for c in cases {
		converted, err := options(t, c.json)
		tileset_source_options_destroy(&converted)
		message, failed := err.?
		if !failed {
			testing.fail_now(t, c.json)
		}
		testing.expectf(t, strings.has_prefix(message, c.error), "%s: %s", c.json, message)
	}
}

// A vector source's promoteId names one property for every source layer, or
// one for each source layer it names.
@(test)
sources__tileset__tests__promote_id_names_a_property_per_source_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The source's promoted id, moved out of its options (a strong reference;
	// release it with `support.arc_release`).
	promote_id := proc(t: ^testing.T, json_: string) -> ^Shared_Promote_Id {
		converted, err := options(t, json_)
		if err != nil {
			testing.fail_now(t, json_)
		}
		shared := converted.promote_id
		converted.promote_id = nil
		tileset_source_options_destroy(&converted)
		if shared == nil {
			testing.fail_now(t, "a promoteId")
		}
		return shared
	}
	every_layer := promote_id(t, `{"type": "vector", "url": "u", "promoteId": "osm_id"}`)
	defer support.arc_release(every_layer)
	every_roads := promote_id_property(&every_layer.promote_id, "roads")
	every_water := promote_id_property(&every_layer.promote_id, "water")
	testing.expectf(
		t,
		every_roads == Maybe(string)("osm_id") && every_water == Maybe(string)("osm_id"),
		"%v, %v",
		every_roads,
		every_water,
	)
	by_layer := promote_id(t, `{"type": "vector", "url": "u", "promoteId": {"roads": "osm_id"}}`)
	defer support.arc_release(by_layer)
	by_layer_roads := promote_id_property(&by_layer.promote_id, "roads")
	by_layer_water := promote_id_property(&by_layer.promote_id, "water")
	testing.expectf(
		t,
		by_layer_roads == Maybe(string)("osm_id") && by_layer_water == nil,
		"%v, %v",
		by_layer_roads,
		by_layer_water,
	)
}

// The style's members win over those of the TileJSON
// `{"tiles": ["tiles"], "minzoom": 4, "maxzoom": 12, "sparse": true}`: zooms,
// encodings, and vector sparseness (raster and raster-dem ignore `sparse`).
@(test)
sources__tileset__tests__the_styles_members_win_over_the_tilejsons :: proc(t: ^testing.T) {
	testkit.begin(t)
	tilejson := transmute([]u8)string(
		`{"tilejson": "2.1.0", "tiles": ["tiles"], "minzoom": 4, "maxzoom": 12, "sparse": true}`,
	)
	terrarium := Maybe(Raster_Encoding)(Raster_Encoding_Terrarium{})
	Members :: struct {
		min_zoom:        u8,
		max_zoom:        u8,
		raster_encoding: Maybe(Raster_Encoding),
		vector_encoding: Maybe(Vector_Encoding),
		sparse:          bool,
	}
	Case :: struct {
		json:     string,
		kind:     Source_Kind,
		expected: Members,
	}
	cases := [?]Case {
		{`{"type": "raster-dem", "url": "u"}`, .Raster_Dem, {4, 12, nil, nil, false}},
		{
			`{"type": "raster-dem", "url": "u", "encoding": "terrarium", "maxzoom": 15}`,
			.Raster_Dem,
			{4, 15, terrarium, nil, false},
		},
		{`{"type": "raster", "url": "u", "maxzoom": 16}`, .Raster, {4, 16, nil, nil, false}},
		{`{"type": "vector", "url": "u", "sparse": false}`, .Geometry, {4, 12, nil, nil, false}},
		{`{"type": "vector", "url": "u", "encoding": "mlt"}`, .Geometry, {4, 12, nil, Vector_Encoding.Mlt, true}},
	}
	for c in cases {
		converted, err := options(t, c.json)
		if err != nil {
			testing.fail_now(t, c.json)
		}
		defer tileset_source_options_destroy(&converted)
		tileset, tileset_err := tileset_source_options_tileset_with_tilejson(&converted, tilejson, c.kind)
		if tileset_err != nil {
			testing.fail_now(t, c.json)
		}
		defer tileset_destroy(&tileset)
		actual := Members {
			min_zoom        = tileset.zoom_range.min,
			max_zoom        = tileset.zoom_range.max,
			raster_encoding = tileset.raster_encoding,
			vector_encoding = tileset.vector_encoding,
			sparse          = tileset.sparse,
		}
		testing.expectf(t, c.expected == actual, "%s: %v", c.json, actual)
	}
}

@(test)
sources__tileset__tests__a_tilejson_that_isnt_one_gives_no_tileset :: proc(t: ^testing.T) {
	testkit.begin(t)
	converted, err := options(t, `{"type": "vector", "url": "u"}`)
	if err != nil {
		testing.fail_now(t, "a vector source")
	}
	defer tileset_source_options_destroy(&converted)
	Case :: struct {
		tilejson: string,
		error:    string,
	}
	cases := [?]Case {
		{"CORRUPTED", "expected value at line 1 column 1"},
		{"{\"name\": \"\xff\"}", "invalid utf-8 sequence of 1 bytes from index 10"},
		{`{"minzoom": 4}`, "source must have tiles"},
		{`{"tiles": "tiles"}`, "invalid tiles"},
	}
	for c in cases {
		tileset, tileset_err := tileset_source_options_tileset_with_tilejson(
			&converted,
			transmute([]u8)c.tilejson,
			.Geometry,
		)
		tileset_destroy(&tileset)
		message, is_err := tileset_err.?
		testing.expectf(t, is_err && message == c.error, "%v", tileset_err)
	}
}

@(test)
sources__tileset__tests__only_vector_sources_serialize_sparse :: proc(t: ^testing.T) {
	testkit.begin(t)
	tileset := Partial_Tileset {
		tiles     = tile_list("t"),
		sparse    = true,
		allocator = context.allocator,
	}
	vector := tileset_vector_source("v", nil, partial_tileset_clone(&tileset))
	defer source_destroy(&vector)
	vector_json := source_serialize(&vector)
	defer serde_json.value_destroy(&vector_json)
	vector_sparse, vector_has_sparse := serde_json.value_get(vector_json, "sparse")
	testing.expect(t, vector_has_sparse && serde_json.value_equal(vector_sparse, true))
	raster := raster_source("r", nil, partial_tileset_clone(&tileset), 256)
	defer source_destroy(&raster)
	raster_json := source_serialize(&raster)
	defer serde_json.value_destroy(&raster_json)
	_, raster_has_sparse := serde_json.value_get(raster_json, "sparse")
	testing.expect(t, !raster_has_sparse)
	dem := raster_dem_source("d", nil, tileset, 256)
	defer source_destroy(&dem)
	dem_json := source_serialize(&dem)
	defer serde_json.value_destroy(&dem_json)
	_, dem_has_sparse := serde_json.value_get(dem_json, "sparse")
	testing.expect(t, !dem_has_sparse)
}

// A promoted id read from the wire owns what it holds, as one from style JSON
// does, and options compare it by value.
@(test)
port__sources__tileset__a_promote_id_crosses_and_compares_by_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	documents := [?]string {
		`{"type": "vector", "url": "u"}`,
		`{"type": "vector", "url": "u", "promoteId": "id"}`,
		`{"type": "vector", "url": "u", "promoteId": "other"}`,
		`{"type": "vector", "url": "u", "promoteId": {"roads": "id", "water": "w"}}`,
		`{"type": "vector", "url": "u", "promoteId": {"roads": "id"}}`,
	}
	for a, i in documents {
		one, _ := options(t, a)
		defer tileset_source_options_destroy(&one)
		for b, j in documents {
			other, _ := options(t, b)
			defer tileset_source_options_destroy(&other)
			testing.expectf(t, tileset_source_options_equal(&one, &other) == (i == j), "%s, %s", a, b)
		}
		if one.promote_id == nil {
			continue
		}
		w := mln_wire.writer_make()
		promote_id_write(&one.promote_id.promote_id, &w)
		bytes_, err := mln_wire.writer_finish(w)
		defer delete(bytes_)
		testing.expect(t, err == nil)
		r := mln_wire.Reader {
			bytes = bytes_[:],
		}
		read, ok := promote_id_read(Promote_Id, &r)
		defer promote_id_destroy(&read)
		testing.expect(t, ok && promote_id_equal(&read, &one.promote_id.promote_id))
		clone := promote_id_clone(&read)
		defer promote_id_destroy(&clone)
		testing.expect(t, promote_id_equal(&read, &clone))
	}
}
