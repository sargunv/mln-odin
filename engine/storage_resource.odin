package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Token that may appear in a tile URL template.
@(private = "file")
Tile_Template_Token :: enum {
	Z,
	X,
	Y,
	Quadkey,
	Bbox,
	Bbox_Epsg3857,
	Prefix,
	Ratio,
}

// `ok` is false for no token's name.
@(private = "file", require_results)
tile_template_token_from_str :: proc(s: string) -> (token: Tile_Template_Token, ok: bool) {
	switch s {
	case "z":
		return .Z, true
	case "x":
		return .X, true
	case "y":
		return .Y, true
	case "quadkey":
		return .Quadkey, true
	case "bbox":
		return .Bbox, true
	case "bbox-epsg-3857":
		return .Bbox_Epsg3857, true
	case "prefix":
		return .Prefix, true
	case "ratio":
		return .Ratio, true
	}
	return {}, false
}

// The kind of a resource. The values are stored in the offline database.
// derive(Debug)
Kind :: enum u8 {
	Unknown = 0,
	Style,
	Source,
	Tile,
	Glyphs,
	Sprite_Image,
	Sprite_JSON,
	Image,
	// A file that a plugin layer type loads, named by one of its resource
	// properties.
	Plugin,
}

Resource_Priority :: enum {
	Regular,
	Low,
}

// The value that a `Request_Order` and its clones share.
@(private = "file")
Request_Order_Data :: struct {
	using arc: support.Arc,
	order:     u32, // atomic
}

// Where a request stands among the waiting requests of its
// `Resource_Priority`: a file source that makes requests wait starts the one
// with the lowest value first, and those with the same value in the order they
// came.
//
// A clone shares the value, so whoever made a request can change where it
// stands while it waits, through the `Resource` it kept. A request that
// has started isn't affected. Crosses threads.
Request_Order :: distinct ^Request_Order_Data // Strong.

// A value of its own, zero. Returns memory from `allocator`; free it with
// `request_order_destroy`.
@(require_results)
request_order_default :: proc(allocator := context.allocator) -> Request_Order {
	return Request_Order(support.arc_create(Request_Order_Data{}, allocator))
}

// A handle that shares the value; free it with `request_order_destroy`.
@(require_results)
request_order_clone :: proc(self: ^Request_Order) -> Request_Order {
	return Request_Order(support.arc_clone((^Request_Order_Data)(self^)))
}

request_order_destroy :: proc(self: ^Request_Order) {
	support.arc_release(self^)
	self^ = nil
}

@(require_results)
request_order_get :: proc(self: ^Request_Order) -> u32 {
	return sync.atomic_load_explicit(&self^.order, .Relaxed)
}

@(private)
request_order_set :: proc(self: ^Request_Order, order: u32) {
	sync.atomic_store_explicit(&self^.order, order, .Relaxed)
}

Usage :: enum {
	Online,
	Offline,
}

Storage_Policy :: enum {
	Permanent,
	Volatile,
}

// It holds no allocator: `resource_tile_data_clone` and
// `resource_tile_data_destroy` take it, a `Resource`'s being the resource's.
Resource_Tile_Data :: struct {
	url_template: string, // Owned.
	// Private to this package.
	pixel_ratio:  u8,
	x:            u32,
	y:            u32,
	z:            u8,
	format:       Tile_Format,
}

// Returns memory from `allocator`; free it with `resource_tile_data_destroy`.
@(require_results)
resource_tile_data_clone :: proc(self: ^Resource_Tile_Data, allocator := context.allocator) -> Resource_Tile_Data {
	copied := self^
	copied.url_template = strings.clone(self.url_template, allocator)
	return copied
}

// The template came from `allocator`.
resource_tile_data_destroy :: proc(self: ^Resource_Tile_Data, allocator := context.allocator) {
	delete(self.url_template, allocator)
	self^ = {}
}

@(require_results)
resource_tile_data_equal :: proc(a, b: ^Resource_Tile_Data) -> bool {
	return a^ == b^
}

when HAS_AMBIENT_CACHE {
	// The identity of a tile in the ambient caches and offline regions: two
	// tile resources with equal keys share one stored copy. `==` compares two.
	@(private)
	Resource_Tile_Key :: struct {
		// The tileset's URL template, or the tile's own URL when the template,
		// pixel ratio and coordinates don't decide what the URL fetches: for a
		// `{bbox}` template, whose box is in the tile matrix set of the map's
		// world, and for an empty template.
		template:    string, // Borrowed: valid while its resource is unchanged.
		pixel_ratio: u8,
		x:           u32,
		y:           u32,
		z:           u8,
		format:      Tile_Format,
	}
}

// What a tile's data is, which decides the media types that an HTTP
// request for it accepts and distinguishes cached tile representations.
Tile_Format :: enum {
	// A Mapbox Vector Tile.
	Mvt,
	// A MapLibre Tile.
	Mlt,
	// An image: a raster or raster-dem tile.
	Image,
}

// Where a resource may be loaded from.
Loading_Method :: enum {
	// From the cache only.
	Cache_Only,
	// From the network only.
	Network_Only,
	// From the cache or the network.
	All,
}

// Whether the resource may come from the cache.
@(require_results)
loading_method_allows_cache :: proc(self: Loading_Method) -> bool {
	return self == .Cache_Only || self == .All
}

// Whether the resource may come from the network.
@(require_results)
loading_method_allows_network :: proc(self: Loading_Method) -> bool {
	return self == .Network_Only || self == .All
}

// A previously cached copy being revalidated: its HTTP validators, caching
// rules, and any `must-revalidate` bytes held back until a 304 confirms them.
//
// The zero value owns nothing. Free one with `prior_destroy`. Crosses threads.
Prior :: struct {
	modified:  Maybe(Timestamp),
	etag:      Maybe(string), // Owned.
	caching:   Caching,
	// Stale bytes held back for `must-revalidate` until a 304 Not Modified
	// confirms them; nil when the requester already holds a usable copy.
	withheld:  Data, // Strong.
	// What `etag` is from; whoever sets one sets it. Not compared.
	allocator: runtime.Allocator,
}

// Shares the withheld bytes. Returns memory from `allocator`; free it with
// `prior_destroy`.
@(require_results)
prior_clone :: proc(self: ^Prior, allocator := context.allocator) -> Prior {
	copied := Prior {
		modified  = self.modified,
		caching   = self.caching,
		withheld  = support.arc_clone(self.withheld),
		allocator = allocator,
	}
	if etag, ok := self.etag.?; ok {
		copied.etag = strings.clone(etag, allocator)
	}
	return copied
}

// Nil is allowed.
prior_destroy :: proc(self: ^Prior) {
	if self == nil {
		return
	}
	if etag, ok := self.etag.?; ok {
		delete(etag, self.allocator)
	}
	support.arc_release(self.withheld)
	self^ = {}
}

@(require_results)
prior_equal :: proc(a, b: ^Prior) -> bool {
	return a.modified == b.modified && a.etag == b.etag && a.caching == b.caching && data_equal(a.withheld, b.withheld)
}

// Builds prior metadata from a usable copy that the requester already has.
// Returns memory from `allocator`; free it with `prior_destroy`.
@(require_results)
prior_from_response :: proc(response: ^Response, allocator := context.allocator) -> Prior {
	prior := Prior {
		modified  = response.modified,
		caching   = response.caching,
		allocator = allocator,
	}
	if etag, ok := response.etag.?; ok {
		prior.etag = strings.clone(etag, allocator)
	}
	return prior
}

// Builds prior metadata for a copy withheld from the requester until the
// server confirms it with 304 Not Modified. It shares the response's bytes.
// Returns memory from `allocator`; free it with `prior_destroy`.
@(require_results)
prior_withholding :: proc(response: ^Response, allocator := context.allocator) -> Prior {
	prior := prior_from_response(response, allocator)
	prior.withheld = support.arc_clone(response_data(response))
	return prior
}

// A request for a resource: what to load, from where, and how.
//
// Free one with `resource_destroy`. Crosses threads.
Resource :: struct {
	kind:                    Kind,
	loading_method:          Loading_Method,
	usage:                   Usage,
	priority:                Resource_Priority,
	// Zero, ahead of every request that sets it, unless the requester says
	// otherwise.
	order:                   Request_Order, // Owned.
	url:                     string, // Owned.

	// Includes auxiliary data if this is a tile request.
	tile_data:               Maybe(Resource_Tile_Data), // Owned.

	// The first and last byte to load.
	data_range:              Maybe([2]u64),
	// The cached copy being revalidated, if any.
	prior:                   Maybe(Prior), // Owned.
	minimum_update_interval: time.Duration,
	storage_policy:          Storage_Policy,
	// What `url` and the tile data's template are from: whoever replaces one
	// frees the old one to it, and allocates the new one from it.
	allocator:               runtime.Allocator,
}

// Shares the order's value and the prior copy's bytes. Returns memory from
// `allocator`; free it with `resource_destroy`.
@(require_results)
resource_clone :: proc(self: ^Resource, allocator := context.allocator) -> Resource {
	copied := Resource {
		kind                    = self.kind,
		loading_method          = self.loading_method,
		usage                   = self.usage,
		priority                = self.priority,
		order                   = request_order_clone(&self.order),
		url                     = strings.clone(self.url, allocator),
		data_range              = self.data_range,
		minimum_update_interval = self.minimum_update_interval,
		storage_policy          = self.storage_policy,
		allocator               = allocator,
	}
	if tile_data, ok := &self.tile_data.?; ok {
		copied.tile_data = resource_tile_data_clone(tile_data, allocator)
	}
	if prior, ok := &self.prior.?; ok {
		copied.prior = prior_clone(prior, allocator)
	}
	return copied
}

resource_destroy :: proc(self: ^Resource) {
	request_order_destroy(&self.order)
	delete(self.url, self.allocator)
	if tile_data, ok := &self.tile_data.?; ok {
		resource_tile_data_destroy(tile_data, self.allocator)
	}
	if prior, ok := &self.prior.?; ok {
		prior_destroy(prior)
	}
	self^ = {}
}

// Row `y` of zoom `z` counted from the other edge of the zoom's rows: the
// TMS scheme counts rows from the bottom, XYZ from the top. A zoom above 32
// leaves the row as it is.
@(private, require_results)
flipped_row :: proc(y: u32, z: u8) -> u32 {
	if z > 32 {
		return y
	}
	return u32((u64(1) << z) - 1 - u64(y))
}

// Returns memory from `allocator`.
@(private = "file", require_results)
quad_key :: proc(x, y: u32, z: u8, allocator := context.allocator) -> string {
	key := make([]u8, z, allocator)
	for &digit, i in key {
		digit = '0' + quadrant(x, y, u32(int(z) - 1 - i))
	}
	return string(key)
}

// The quadrant of tile `x`, `y` at its `bit`: 1 for the column's bit, plus
// 2 for the row's. Bits past a `u32`'s are 0.
@(private = "file", require_results)
quadrant :: proc(x, y, bit: u32) -> u8 {
	set :: proc(v, bit: u32) -> bool {
		return bit < 32 && (v >> bit) & 1 != 0
	}
	return u8(set(x, bit)) + 2 * u8(set(y, bit))
}

// The box of the tile in column `x` and row `y`, counted from the top, at
// zoom `z` of `tile_matrix_set`, in its units, y up: `minX,minY,maxX,maxY`.
// Returns memory from `allocator`.
@(private = "file", require_results)
tile_bbox_in :: proc(
	tile_matrix_set: ^mln_style.Tile_Matrix_Set,
	x, y: u32,
	z: u8,
	allocator := context.allocator,
) -> string {
	tiles := support.powi(f64(2.0), i32(z))
	tile_extent := tile_matrix_set.extent_at_zoom0 / tiles
	grid_min_x := tile_matrix_set.origin.x
	grid_max_y := tile_matrix_set.origin.y
	grid_min_y := grid_max_y - tile_matrix_set.extent_at_zoom0
	row_from_bottom := tiles - f64(y) - 1.0
	return strings.join(
		{
			mln_style.to_string_double(grid_min_x + f64(x) * tile_extent, context.temp_allocator),
			mln_style.to_string_double(grid_min_y + row_from_bottom * tile_extent, context.temp_allocator),
			mln_style.to_string_double(grid_min_x + (f64(x) + 1.0) * tile_extent, context.temp_allocator),
			mln_style.to_string_double(grid_min_y + (row_from_bottom + 1.0) * tile_extent, context.temp_allocator),
		},
		",",
		allocator,
	)
}

// How the tokens of a tile URL template address a tile: the scheme its
// `{y}` counts rows in, and the tile matrix set of the map's world, whose
// units its `{bbox}` is in. A `mln_style.Scheme` converts to the addressing in
// `mln_style.TILE_MATRIX_SET_WEB_MERCATOR`, the grid of Mercator and the globe
// (`tile_addressing_from_scheme`). `==` compares two.
Tile_Addressing :: struct {
	scheme:          mln_style.Scheme,
	tile_matrix_set: mln_style.Tile_Matrix_Set,
}

// The addressing of a scheme on the Web Mercator grid.
@(require_results)
tile_addressing_from_scheme :: proc(scheme: mln_style.Scheme) -> Tile_Addressing {
	return {scheme = scheme, tile_matrix_set = mln_style.TILE_MATRIX_SET_WEB_MERCATOR}
}

// Returns memory from `allocator`.
@(private = "file", require_results)
sprite_url :: proc(base: string, pixel_ratio: f32, extension: string, allocator := context.allocator) -> string {
	fragment := strings.index_byte(base, '#')
	if fragment < 0 {
		fragment = len(base)
	}
	query := strings.index_byte(base, '?')
	if query < 0 || query >= fragment {
		query = fragment // none
	}
	suffix := "@2x" if pixel_ratio > 1.0 else ""
	return strings.concatenate({base[:query], suffix, extension, base[query:fragment]}, allocator)
}

// Returns memory from `allocator`.
@(private = "file", require_results)
encode_font_stack :: proc(font_stack: ^Font_Stack, allocator := context.allocator) -> string {
	return encode_component(font_stack_to_string(font_stack, context.temp_allocator), allocator)
}

// `value` as one component of a URL's path. Returns memory from `allocator`.
@(private, require_results)
encode_component :: proc(value: string, allocator := context.allocator) -> string {
	hex := "0123456789abcdef"
	encoded := strings.builder_make(allocator)
	for byte_ in transmute([]u8)value {
		if support.is_ascii_alphanumeric(byte_) || byte_ == '-' || byte_ == '_' || byte_ == '.' || byte_ == '~' {
			strings.write_byte(&encoded, byte_)
		} else {
			strings.write_byte(&encoded, '%')
			strings.write_byte(&encoded, hex[byte_ >> 4])
			strings.write_byte(&encoded, hex[byte_ & 0x0f])
		}
	}
	return strings.to_string(encoded)
}

// Copies `url`. Returns memory from `allocator`; free it with
// `resource_destroy`.
@(private, require_results)
resource_make :: proc(kind: Kind, url: string, allocator := context.allocator) -> Resource {
	return resource_with_tile_data(kind, url, nil, .All, allocator)
}

// Copies `url`. Takes ownership of `tile_data`, whose template is from
// `allocator`. Returns memory from `allocator`; free it with
// `resource_destroy`.
@(private, require_results)
resource_with_tile_data :: proc(
	kind: Kind,
	url: string,
	tile_data: Maybe(Resource_Tile_Data),
	loading_method: Loading_Method,
	allocator := context.allocator,
) -> Resource {
	return {
		kind = kind,
		loading_method = loading_method,
		usage = .Online,
		priority = .Regular,
		order = request_order_default(allocator),
		url = strings.clone(url, allocator),
		tile_data = tile_data,
		storage_policy = .Permanent,
		allocator = allocator,
	}
}

// Takes the validators and caching rules of `response`, a copy of the
// resource, as the prior copy's. The requester has that copy, so no data
// waits for it. The prior copy, which replaces and frees the one before, is
// from the resource's allocator.
resource_set_prior :: proc(self: ^Resource, response: ^Response) {
	prior := prior_from_response(response, self.allocator)
	if previous, ok := &self.prior.?; ok {
		prior_destroy(previous)
	}
	self.prior = prior
}

// Takes `response` as a withheld prior copy so a 304 Not Modified can
// deliver its bytes. The prior copy, which replaces and frees the one before,
// is from the resource's allocator.
resource_withhold_prior :: proc(self: ^Resource, response: ^Response) {
	prior := prior_withholding(response, self.allocator)
	if previous, ok := &self.prior.?; ok {
		prior_destroy(previous)
	}
	self.prior = prior
}

when ODIN_TEST || HAS_AMBIENT_CACHE {
	@(private)
	resource_set_priority :: proc(self: ^Resource, p: Resource_Priority) {
		self.priority = p
	}
}

when HAS_CACHE_DATABASE {
	@(private)
	resource_set_usage :: proc(self: ^Resource, u: Usage) {
		self.usage = u
	}
}

when HAS_AMBIENT_CACHE {
	// The key that caches store this tile under; `ok` is false for a resource
	// that isn't a tile with its address, which they store by its URL. The key
	// borrows from `self`.
	@(private, require_results)
	resource_tile_key :: proc(self: ^Resource) -> (key: Resource_Tile_Key, ok: bool) {
		if self.kind != .Tile {
			return {}, false
		}
		tile := (&self.tile_data.?) or_return
		template := tile.url_template
		if tile.url_template == "" || strings.contains(tile.url_template, "{bbox") {
			template = self.url
		}
		key = {
			template    = template,
			pixel_ratio = tile.pixel_ratio,
			x           = tile.x,
			y           = tile.y,
			z           = tile.z,
			format      = tile.format,
		}
		return key, true
	}
}

// Copies `url`. Returns memory from `allocator`; free it with
// `resource_destroy`.
@(require_results)
resource_style :: proc(url: string, allocator := context.allocator) -> Resource {
	return resource_make(.Style, url, allocator)
}

// Copies `url`. Returns memory from `allocator`; free it with
// `resource_destroy`.
@(require_results)
resource_source :: proc(url: string, allocator := context.allocator) -> Resource {
	return resource_make(.Source, url, allocator)
}

// Copies `url`. Returns memory from `allocator`; free it with
// `resource_destroy`.
@(require_results)
resource_image :: proc(url: string, allocator := context.allocator) -> Resource {
	return resource_make(.Image, url, allocator)
}

// A file that a plugin layer type loads. Copies `url`. Returns memory from
// `allocator`; free it with `resource_destroy`.
@(require_results)
resource_plugin :: proc(url: string, allocator := context.allocator) -> Resource {
	return resource_make(.Plugin, url, allocator)
}

// Returns memory from `allocator`; free it with `resource_destroy`.
@(require_results)
resource_sprite_image :: proc(base: string, pixel_ratio: f32, allocator := context.allocator) -> Resource {
	return resource_make(.Sprite_Image, sprite_url(base, pixel_ratio, ".png", context.temp_allocator), allocator)
}

// Returns memory from `allocator`; free it with `resource_destroy`.
@(require_results)
resource_sprite_json :: proc(base: string, pixel_ratio: f32, allocator := context.allocator) -> Resource {
	return resource_make(.Sprite_JSON, sprite_url(base, pixel_ratio, ".json", context.temp_allocator), allocator)
}

// `glyph_range` is the first and the last character code. Returns memory from
// `allocator`; free it with `resource_destroy`.
@(require_results)
resource_glyphs :: proc(
	url_template: string,
	font_stack: ^Font_Stack,
	glyph_range: [2]u16,
	allocator := context.allocator,
) -> Resource {
	Glyphs :: struct {
		font_stack: ^Font_Stack,
		range:      [2]u16,
	}
	url := replace_tokens(url_template, proc(token: string, glyphs: Glyphs) -> (value: string, ok: bool) {
			switch token {
			case "fontstack":
				return encode_font_stack(glyphs.font_stack, context.temp_allocator), true
			case "range":
				return fmt.tprintf("%d-%d", glyphs.range[0], glyphs.range[1]), true
			}
			return "", false
		}, Glyphs{font_stack, glyph_range}, context.temp_allocator)
	return resource_make(.Glyphs, url, allocator)
}

// Copies `url`. Returns memory from `allocator`; free it with
// `resource_destroy`.
@(private, require_results)
resource_font_face :: proc(url: string, allocator := context.allocator) -> Resource {
	return resource_make(.Glyphs, url, allocator)
}

// The tile that a URL template's tokens describe.
@(private = "file")
Template_Tile :: struct {
	pixel_ratio:     f32,
	x, y:            u32,
	row:             u32, // `y` before the scheme flips it
	z:               u8,
	tile_matrix_set: mln_style.Tile_Matrix_Set,
}

// The value of a tile URL template's `token` for the tile `self`, in temp
// memory; `ok` is false for an unknown token.
@(private = "file")
template_tile_token_value :: proc(token: string, self: ^Template_Tile) -> (value: string, ok: bool) {
	hex := "0123456789abcdef"
	switch tile_template_token_from_str(token) or_return {
	case .Z:
		return fmt.tprintf("%d", self.z), true
	case .X:
		return fmt.tprintf("%d", self.x), true
	case .Y:
		return fmt.tprintf("%d", self.y), true
	case .Quadkey:
		return quad_key(self.x, self.y, self.z, context.temp_allocator), true
	case .Bbox:
		return tile_bbox_in(&self.tile_matrix_set, self.x, self.row, self.z, context.temp_allocator), true
	case .Bbox_Epsg3857:
		web_mercator := mln_style.TILE_MATRIX_SET_WEB_MERCATOR
		return tile_bbox_in(&web_mercator, self.x, self.row, self.z, context.temp_allocator), true
	case .Prefix:
		return fmt.tprintf("%c%c", hex[self.x % 16], hex[self.y % 16]), true
	case .Ratio:
		return "@2x" if self.pixel_ratio > 1.0 else "", true
	}
	return "", false
}

// The request of tile `x`, `y` at zoom `z` of a tileset whose URL template is
// `url_template`. `addressing` is the tileset's scheme and the tile matrix set
// of the map's world, which `{bbox}` gives the tile's box in, as
// `{bbox-epsg-3857}` gives it in `mln_style.TILE_MATRIX_SET_WEB_MERCATOR`;
// `tile_addressing_from_scheme` makes it for a scheme alone. The TMS scheme
// flips `{y}`; both boxes stay the box of the tile that `y` names.
//
// Returns memory from `allocator`; free it with `resource_destroy`.
@(require_results)
resource_tile :: proc(
	url_template: string,
	pixel_ratio: f32,
	x, y: u32,
	z: u8,
	addressing: Tile_Addressing,
	format: Tile_Format,
	loading_method: Loading_Method,
	allocator := context.allocator,
) -> Resource {
	supports_ratio := strings.contains(url_template, "{ratio}")
	template_y := flipped_row(y, z) if addressing.scheme == .Tms else y
	tile := Template_Tile {
		pixel_ratio     = pixel_ratio,
		x               = x,
		y               = template_y,
		row             = y,
		z               = z,
		tile_matrix_set = addressing.tile_matrix_set,
	}
	url := replace_tokens(url_template, template_tile_token_value, &tile, context.temp_allocator)
	return resource_with_tile_data(
		.Tile,
		url,
		Resource_Tile_Data {
			url_template = strings.clone(url_template, allocator),
			pixel_ratio = 2 if supports_ratio && pixel_ratio > 1.0 else 1,
			x = x,
			y = template_y,
			z = z,
			format = format,
		},
		loading_method,
		allocator,
	)
}
