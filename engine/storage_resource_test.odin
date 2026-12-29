#+test
#+private file
package mln_engine

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// A tile's column, row and zoom.
Tile_Case :: struct {
	x: u32,
	y: u32,
	z: u8,
}

// A tile's URL fills in its template's tokens, and the tile keeps its
// address: its row as the scheme counts it, and the map's pixel ratio
// only for a template that asks for one, else 1.
@(test)
storage__resource__tests__a_tile_url_fills_in_its_template :: proc(t: ^testing.T) {
	testkit.begin(t)
	MERCATOR_BOX :: "-20037508.342789244,0,0,20037508.342789244"
	Case :: struct {
		template:    string,
		tile:        Tile_Case,
		map_ratio:   f32,
		scheme:      mln_style.Scheme,
		url:         string,
		stored_y:    u32,
		pixel_ratio: u8,
	}
	// odinfmt: disable
	cases := []Case{
		{"http://example.com/{z}/{x}/{y}{ratio}.png", {1, 2, 3}, 2.0, .Xyz, "http://example.com/3/1/2@2x.png", 2, 2},
		{"http://example.com/{z}/{x}/{y}{ratio}.png", {1, 2, 3}, 2.0, .Tms, "http://example.com/3/1/5@2x.png", 5, 2},
		{"http://example.com/{z}/{x}/{y}{ratio}.png", {1, 2, 3}, 1.0, .Xyz, "http://example.com/3/1/2.png", 2, 1},
		{"http://example.com/{prefix}/{z}/{x}/{y}.mvt", {1, 2, 3}, 2.0, .Xyz, "http://example.com/12/3/1/2.mvt", 2, 1},
		{"http://example.com/{quadkey}.png", {0, 0, 1}, 2.0, .Xyz, "http://example.com/0.png", 0, 1},
		{"http://example.com/{quadkey}.png", {0, 0, 2}, 2.0, .Xyz, "http://example.com/00.png", 0, 1},
		{"http://example.com/{quadkey}.png", {1, 1, 2}, 2.0, .Xyz, "http://example.com/03.png", 1, 1},
		{"http://example.com/{quadkey}.png", {29, 3, 6}, 2.0, .Xyz, "http://example.com/011123.png", 3, 1},
		{"http://example.com/{quadkey}.png", {22914, 52870, 17}, 2.0, .Xyz, "http://example.com/02301322130000230.png", 52870, 1},
		{"http://example.com/?bbox={bbox-epsg-3857}", {0, 0, 1}, 2.0, .Xyz, "http://example.com/?bbox=" + MERCATOR_BOX, 0, 1},
		{"http://example.com/?bbox={bbox}", {0, 0, 1}, 2.0, .Xyz, "http://example.com/?bbox=" + MERCATOR_BOX, 0, 1},
	}
	// odinfmt: enable
	for c in cases {
		x, y, z := c.tile.x, c.tile.y, c.tile.z
		resource := resource_tile(c.template, c.map_ratio, x, y, z, tile_addressing_from_scheme(c.scheme), .Mvt, .All)
		defer resource_destroy(&resource)
		testing.expectf(
			t,
			resource.kind == .Tile && resource.url == c.url,
			"%s %d/%d/%d: %v %s",
			c.template,
			x,
			y,
			z,
			resource.kind,
			resource.url,
		)
		tile, ok := resource.tile_data.?
		testing.expectf(t, ok, "%s %d/%d/%d", c.template, x, y, z)
		testing.expectf(
			t,
			tile.url_template == c.template &&
			tile.pixel_ratio == c.pixel_ratio &&
			tile.x == x &&
			tile.y == c.stored_y &&
			tile.z == z,
			"%s %d/%d/%d: %v",
			c.template,
			x,
			y,
			z,
			tile,
		)
	}
}

// The URL of tile `x`, `y` at zoom `z` of `url` in the identity
// projection's tile matrix set, whose root tile spans -90 to 90. Returns temp
// memory.
identity_tile_url :: proc(url: string, x, y: u32, z: u8, scheme: mln_style.Scheme) -> string {
	tile_matrix_set := mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-90.0, 90.0}, 180.0}
	addressing := Tile_Addressing {
		scheme          = scheme,
		tile_matrix_set = tile_matrix_set,
	}
	return tile_url(url, {x, y, z}, addressing)
}

// The URL of an image tile. Returns temp memory.
tile_url :: proc(template: string, tile: Tile_Case, addressing: Tile_Addressing) -> string {
	resource := resource_tile(template, 1.0, tile.x, tile.y, tile.z, addressing, .Image, .All)
	defer resource_destroy(&resource)
	return strings.clone(resource.url, context.temp_allocator)
}

// Zoom 32 flips unsigned `u32` rows cleanly; zooms past 32 leave the row
// as it is, and a quadkey's digits past a `u32`'s bits are 0.
@(test)
storage__resource__tests__rows_and_quadkeys_at_high_zooms :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		template: string,
		tile:     Tile_Case,
		scheme:   mln_style.Scheme,
		url:      string,
	}
	deep := strings.concatenate({strings.repeat("0", 33, context.temp_allocator), "1"}, context.temp_allocator)
	cases := []Case {
		{"{y}", {0, 0, 31}, .Tms, "2147483647"},
		{"{y}", {0, 5, 32}, .Tms, "4294967290"},
		{"{x}/{y}", {2_147_483_648, 2_147_483_648, 32}, .Xyz, "2147483648/2147483648"},
		{"{y}", {0, 5, 33}, .Tms, "5"},
		{"{y}", {0, 5, max(u8)}, .Tms, "5"},
		{"{quadkey}", {1, 0, 34}, .Xyz, deep},
	}
	for c in cases {
		x, y, z := c.tile.x, c.tile.y, c.tile.z
		url := identity_tile_url(c.template, x, y, z, c.scheme)
		testing.expectf(t, url == c.url, "%s at %d/%d/%d: %s", c.template, x, y, z, url)
	}
}

// `{bbox}` is the tile's box in the tile matrix set of the map's
// projection; `{bbox-epsg-3857}` is always in EPSG:3857 meters.
@(test)
storage__resource__tests__tile_bbox_in_a_registered_projections_tile_matrix_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	TEMPLATE :: "http://example.com/?bbox={bbox}"
	testing.expect_value(t, identity_tile_url(TEMPLATE, 1, 0, 1, .Xyz), "http://example.com/?bbox=0,0,90,90")
	testing.expect_value(t, identity_tile_url(TEMPLATE, 0, 1, 1, .Xyz), "http://example.com/?bbox=-90,-90,0,0")
	testing.expect_value(t, identity_tile_url(TEMPLATE, 3, 3, 2, .Xyz), "http://example.com/?bbox=45,-90,90,-45")
	// `{bbox-epsg-3857}` is in EPSG:3857 meters in any projection.
	testing.expect_value(
		t,
		identity_tile_url("http://example.com/?bbox={bbox-epsg-3857}", 0, 0, 1, .Xyz),
		"http://example.com/?bbox=-20037508.342789244,0,0,20037508.342789244",
	)
}

// The TMS scheme flips only `{y}`: `{bbox}` stays the box of the tile.
@(test)
storage__resource__tests__tms_flips_only_y_and_bbox_stays_the_box_of_the_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	url := identity_tile_url("http://example.com/{y}?bbox={bbox}", 1, 0, 1, .Tms)
	testing.expect_value(t, url, "http://example.com/1?bbox=0,0,90,90")
}

expect_bbox :: proc(
	t: ^testing.T,
	tile_matrix_set: mln_style.Tile_Matrix_Set,
	tile: Tile_Case,
	scheme: mln_style.Scheme,
	path: string,
	box: [4]f64,
	loc := #caller_location,
) {
	addressing := Tile_Addressing {
		scheme          = scheme,
		tile_matrix_set = tile_matrix_set,
	}
	url := tile_url("http://example.com/{z}/{x}/{y}?bbox={bbox}", tile, addressing)
	prefix := fmt.tprintf("http://example.com/%s?bbox=", path)
	if !testing.expect(t, strings.has_prefix(url, prefix), url, loc = loc) {
		return
	}
	numbers := strings.split(url[len(prefix):], ",", context.temp_allocator)
	extent := tile_matrix_set.extent_at_zoom0
	if !testing.expect(t, len(numbers) == 4, url, loc = loc) {
		return
	}
	for expected, i in box {
		actual, ok := strconv.parse_f64(numbers[i])
		testing.expect(t, ok, url, loc = loc)
		testkit.expect_abs_diff_eq(t, expected, actual, epsilon = extent * 1e-15, loc = loc)
	}
}

// `{bbox}` is the tile's box in the tile matrix set of the map's world,
// Web Mercator's on Mercator, from the tile's own row in either scheme:
// its origin plus the tile's column and row times its extent. A box
// whose numbers aren't exact in binary may round differently in its
// last bits: the tolerance scales with the zoom 0 extent.
@(test)
storage__resource__tests__a_tiles_bbox_is_its_box_in_the_tile_matrix_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	xyz, tms := mln_style.Scheme.Xyz, mln_style.Scheme.Tms

	mercator := mln_style.TILE_MATRIX_SET_WEB_MERCATOR
	expect_bbox(t, mercator, {0, 0, 1}, xyz, "1/0/0", {-20_037_508.342_789_244, 0.0, 0.0, 20_037_508.342_789_244})
	box := [4]f64{-9_783.939_620_502_293, 6_721_566.519_285_258, 0.0, 6_731_350.458_905_76}
	expect_bbox(t, mercator, {2047, 1360, 12}, xyz, "12/2047/1360", box)
	expect_bbox(t, mercator, {2047, 1360, 12}, tms, "12/2047/2735", box)

	// NZTM2000Quad's corners are not whole meters.
	nztm2000_quad := mln_style.Tile_Matrix_Set {
		mln_style.Crs_Point{-3_260_586.728_4, 10_438_190.165_2},
		10_018_754.171_4,
	}
	box = {1_122_618.221_587_5, 4_176_468.808_075_001, 1_748_790.357_299_999_8, 4_802_640.943_787_501}
	expect_bbox(t, nztm2000_quad, {7, 9, 4}, xyz, "4/7/9", box)
	expect_bbox(t, nztm2000_quad, {7, 9, 4}, tms, "4/7/6", box)

	// Every number here is exact in binary, and so are the strings.
	identity := mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-90.0, 90.0}, 180.0}
	url :: proc(tile_matrix_set: mln_style.Tile_Matrix_Set, tile: Tile_Case, scheme: mln_style.Scheme) -> string {
		addressing := Tile_Addressing {
			scheme          = scheme,
			tile_matrix_set = tile_matrix_set,
		}
		return tile_url("http://example.com/{z}/{x}/{y}?bbox={bbox}", tile, addressing)
	}
	testing.expect_value(t, url(identity, {1, 0, 1}, xyz), "http://example.com/1/1/0?bbox=0,0,90,90")
	testing.expect_value(t, url(identity, {1, 0, 1}, tms), "http://example.com/1/1/1?bbox=0,0,90,90")
	epsg3413 := mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-4_194_304.0, 4_194_304.0}, 8_388_608.0}
	testing.expect_value(t, url(epsg3413, {7, 9, 4}, tms), "http://example.com/4/7/6?bbox=-524288,-1048576,0,-524288")
}

@(test)
storage__resource__tests__a_glyph_url_names_its_percent_encoded_font_stack_and_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	TEMPLATE :: "http://example.com/{fontstack}/{range}"
	{
		font_stack := slice.clone_to_dynamic([]string{"stack"}, context.temp_allocator)
		resource := resource_glyphs(TEMPLATE, &font_stack, {0, 255})
		defer resource_destroy(&resource)
		testing.expect_value(t, resource.kind, Kind.Glyphs)
		testing.expect_value(t, resource.url, "http://example.com/stack/0-255")
	}
	{
		font_stack := slice.clone_to_dynamic([]string{"Open Sans", "cø"}, context.temp_allocator)
		resource := resource_glyphs(TEMPLATE, &font_stack, {0, 255})
		defer resource_destroy(&resource)
		testing.expect_value(t, resource.url, "http://example.com/Open%20Sans%2cc%c3%b8/0-255")
	}
}

// A sprite's URL takes its pixel ratio and extension before the query,
// and drops the fragment.
@(test)
storage__resource__tests__a_sprite_url_takes_its_ratio_and_extension_before_the_query :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		url, image, json: string,
	}
	cases := []Case {
		{"http://example.com/sprite", "http://example.com/sprite@2x.png", "http://example.com/sprite@2x.json"},
		{
			"http://example.com/sprite?query=true",
			"http://example.com/sprite@2x.png?query=true",
			"http://example.com/sprite@2x.json?query=true",
		},
		{
			"http://example.com/sprite?query=true#fragment",
			"http://example.com/sprite@2x.png?query=true",
			"http://example.com/sprite@2x.json?query=true",
		},
		{
			"http://example.com/sprite#fragment?ignored=true",
			"http://example.com/sprite@2x.png",
			"http://example.com/sprite@2x.json",
		},
	}
	for c in cases {
		image := resource_sprite_image(c.url, 2.0)
		defer resource_destroy(&image)
		testing.expectf(
			t,
			image.kind == .Sprite_Image && image.url == c.image,
			"%s: %v %s",
			c.url,
			image.kind,
			image.url,
		)
		json := resource_sprite_json(c.url, 2.0)
		defer resource_destroy(&json)
		testing.expectf(t, json.kind == .Sprite_JSON && json.url == c.json, "%s: %v %s", c.url, json.kind, json.url)
	}
}

// A copy of a resource shares the order's value and the withheld bytes, and
// owns the rest.
@(test)
port__storage__resource__a_clone_shares_its_order_and_owns_the_rest :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := resource_tile(
		"http://example.com/{z}/{x}/{y}",
		1.0,
		1,
		2,
		3,
		tile_addressing_from_scheme(.Xyz),
		.Image,
		.All,
	)
	bytes_ := mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{1, 2, 3}))
	defer support.arc_release(bytes_)
	response := response_ok(support.arc_clone(bytes_))
	response.etag = strings.clone("snowfall", response.allocator)
	resource_set_prior(&resource, &response)
	resource_withhold_prior(&resource, &response)
	response_destroy(&response)
	testing.expect_value(t, support.arc_strong_count(bytes_), 2)
	copied := resource_clone(&resource)
	testing.expect_value(t, support.arc_strong_count(bytes_), 3)
	request_order_set(&copied.order, 7)
	testing.expect_value(t, request_order_get(&resource.order), 7)
	resource_destroy(&resource)
	resource_destroy(&resource)
	testing.expect_value(t, support.arc_strong_count(bytes_), 2)
	testing.expect_value(t, request_order_get(&copied.order), 7)
	testing.expect_value(t, copied.url, "http://example.com/3/1/2")
	prior, ok := copied.prior.?
	testing.expect(t, ok && prior.withheld == bytes_)
	testing.expect_value(t, prior.etag, Maybe(string)("snowfall"))
	resource_destroy(&copied)
	testing.expect_value(t, support.arc_strong_count(bytes_), 1)
}

@(test)
port__storage__resource__a_loading_method_names_what_it_allows :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, loading_method_allows_cache(.Cache_Only) && !loading_method_allows_network(.Cache_Only))
	testing.expect(t, !loading_method_allows_cache(.Network_Only) && loading_method_allows_network(.Network_Only))
	testing.expect(t, loading_method_allows_cache(.All) && loading_method_allows_network(.All))
}

// More of the tokens' values: a prefix past 9, a sprite's and a tile's URL at
// the ratio 1, a font name's unreserved characters, and a token of no name.
@(test)
port__storage__resource__urls_of_the_other_tokens :: proc(t: ^testing.T) {
	testkit.begin(t)
	addressing := tile_addressing_from_scheme(.Xyz)
	testing.expect_value(t, tile_url("{prefix}/{ratio}/{Z}", {27, 44, 6}, addressing), "bc//{Z}")
	plain := resource_sprite_image("http://example.com/sprite?a#b?c", 1.0)
	defer resource_destroy(&plain)
	testing.expect_value(t, plain.url, "http://example.com/sprite.png?a")
	font_stack := slice.clone_to_dynamic([]string{"-_.~", "/{"}, context.temp_allocator)
	glyphs := resource_glyphs("{fontstack}|{range}|{z}", &font_stack, {256, max(u16)})
	defer resource_destroy(&glyphs)
	testing.expect_value(t, glyphs.url, "-_.~%2c%2f%7b|256-65535|{z}")
}

@(test)
port__storage__resource__each_kind_has_its_constructor :: proc(t: ^testing.T) {
	testkit.begin(t)
	makers := [?]proc(url: string, allocator := context.allocator) -> Resource {
		resource_style,
		resource_source,
		resource_image,
		resource_plugin,
		resource_font_face,
	}
	kinds := [?]Kind{.Style, .Source, .Image, .Plugin, .Glyphs}
	for make_, i in makers {
		resource := make_("asset://a")
		defer resource_destroy(&resource)
		testing.expect_value(t, resource.kind, kinds[i])
		testing.expect_value(t, resource.url, "asset://a")
		testing.expect_value(t, resource.loading_method, Loading_Method.All)
		testing.expect_value(t, request_order_get(&resource.order), 0)
		testing.expect(t, resource.tile_data == nil && resource.data_range == nil && resource.prior == nil)
	}
}

// A clone has every field of its resource, and a tile's equality covers all of
// it.
@(test)
port__storage__resource__a_clone_has_every_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	addressing := tile_addressing_from_scheme(.Tms)
	resource := resource_tile("http://a/{y}{ratio}", 2.0, 1, 2, 3, addressing, .Mlt, .Network_Only)
	defer resource_destroy(&resource)
	when HAS_CACHE_DATABASE {
		resource_set_usage(&resource, .Offline)
	}
	resource_set_priority(&resource, .Low)
	resource.data_range = [2]u64{5, 9}
	resource.minimum_update_interval = 7
	resource.storage_policy = .Volatile
	copied := resource_clone(&resource)
	defer resource_destroy(&copied)
	testing.expect_value(t, copied.kind, Kind.Tile)
	testing.expect_value(t, copied.loading_method, Loading_Method.Network_Only)
	when HAS_CACHE_DATABASE {
		testing.expect_value(t, copied.usage, Usage.Offline)
	}
	testing.expect_value(t, copied.priority, Resource_Priority.Low)
	testing.expect_value(t, copied.data_range, Maybe([2]u64)([2]u64{5, 9}))
	testing.expect_value(t, copied.minimum_update_interval, 7)
	testing.expect_value(t, copied.storage_policy, Storage_Policy.Volatile)
	tile, ok := &copied.tile_data.?
	if !testing.expect(t, ok) {
		return
	}
	expected := Resource_Tile_Data{"http://a/{y}{ratio}", 2, 1, 5, 3, .Mlt}
	testing.expect(t, resource_tile_data_equal(tile, &expected))
	others := [?]Resource_Tile_Data{expected, expected, expected, expected, expected, expected}
	others[0].url_template = "http://b/{y}{ratio}"
	others[1].pixel_ratio = 1
	others[2].x = 0
	others[3].y = 2
	others[4].z = 4
	others[5].format = .Mvt
	for &other in others {
		testing.expect(t, !resource_tile_data_equal(tile, &other))
	}
}

// Equal prior copies have the same withheld bytes, not the same reference.
@(test)
port__storage__resource__priors_are_equal_by_their_contents :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_of :: proc(byte_: u8) -> Data {
		return mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{1, byte_}))
	}
	prior :: proc() -> Prior {
		return {
			modified = Timestamp(1),
			etag = strings.clone("a"),
			caching = {expires = Timestamp(2)},
			withheld = bytes_of(2),
			allocator = context.allocator,
		}
	}
	one := prior()
	defer prior_destroy(&one)
	for change in 0 ..= 5 {
		other := prior()
		defer prior_destroy(&other)
		switch change {
		case 1:
			other.modified = nil
		case 2:
			delete(other.etag.?)
			other.etag = nil
		case 3:
			other.caching.must_revalidate = true
		case 4:
			support.arc_release(other.withheld)
			other.withheld = nil
		case 5:
			support.arc_release(other.withheld)
			other.withheld = bytes_of(3)
		}
		testing.expectf(t, prior_equal(&one, &other) == (change == 0), "change %d", change)
	}
}

when HAS_AMBIENT_CACHE {
	// A tile's cache key is its template's, or its URL's for a template that
	// doesn't decide what the URL fetches; nothing but a tile has one.
	@(test)
	port__storage__resource__a_tile_key_names_what_a_tiles_url_fetches :: proc(t: ^testing.T) {
		testkit.begin(t)
		addressing := tile_addressing_from_scheme(.Tms)
		templates := [?]string{"http://a/{z}/{x}/{y}{ratio}", "http://a/{bbox}", "http://a/{bbox-epsg-3857}", ""}
		for template, i in templates {
			resource := resource_tile(template, 2.0, 1, 2, 3, addressing, .Mlt, .All)
			defer resource_destroy(&resource)
			if template == "" {
				resource.url = strings.clone("http://a/of/its/own", resource.allocator)
			}
			key, ok := resource_tile_key(&resource)
			testing.expect(t, ok)
			expected := Resource_Tile_Key{template if i == 0 else resource.url, 2 if i == 0 else 1, 1, 5, 3, .Mlt}
			testing.expectf(t, key == expected, "%s: %v", template, key)
			resource.kind = .Image
			_, ok = resource_tile_key(&resource)
			testing.expect(t, !ok)
		}
		style_ := resource_style("http://a/style.json")
		defer resource_destroy(&style_)
		style_.kind = .Tile
		_, ok := resource_tile_key(&style_)
		testing.expect(t, !ok)
	}
}
