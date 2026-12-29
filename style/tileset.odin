package mln_style

import "base:runtime"
import "core:slice"
import "core:strings"

Scheme :: enum u8 {
	Xyz,
	Tms,
}

// How a raster DEM tileset encodes elevation in its pixels.
// derive(Wire)
Raster_Encoding :: union #no_nil {
	Raster_Encoding_Mapbox,
	Raster_Encoding_Terrarium,
	Raster_Encoding_Custom,
}

// Mapbox DEM
Raster_Encoding_Mapbox :: struct {}

// Terrarium DEM
Raster_Encoding_Terrarium :: struct {}

// The style spec's `custom` DEM: a pixel's elevation is
// `r * red_factor + g * green_factor + b * blue_factor - base_shift`,
// with each channel from 0 to 255.
Raster_Encoding_Custom :: struct {
	red_factor:   f32,
	green_factor: f32,
	blue_factor:  f32,
	base_shift:   f32,
}

Vector_Encoding :: enum u8 {
	// Mapbox Vector Tiles (MVT)
	Mapbox,
	// MapLibre Tiles
	Mlt,
}

// A source's TileJSON. TileJSON also includes center and zoom, which the
// renderer doesn't use.
//
// Make one with `tileset_default` and free it with `tileset_destroy`.
Tileset :: struct {
	tiles:           [dynamic]string, // Owned, with the strings.
	zoom_range:      Range(u8),
	attribution:     string, // Owned.
	scheme:          Scheme,
	raster_encoding: Maybe(Raster_Encoding),
	vector_encoding: Maybe(Vector_Encoding),
	bounds:          Maybe(Lat_Lng_Bounds),
	// A vector source's `sparse`: whether the tileset leaves tiles out. When
	// `true`, a tile that the tileset doesn't have (a 404 or an absent archive
	// tile) is drawn from its nearest existing ancestor, at most
	// `TILESET_SPARSE_REACH` zoom levels up and not below the tileset's
	// minimum zoom, and is empty without one; when `false`, it is empty.
	// Raster and raster-dem tilesets ignore this field and always fall back
	// to an ancestor on 404. Either way, a response without content, such as
	// a 204, is a tile with nothing in it.
	sparse:          bool,
	allocator:       runtime.Allocator,
}

// How many zoom levels up an ancestor may stand in for a tile the tileset
// doesn't have.
TILESET_SPARSE_REACH :: u8(10)

// Returns memory from `allocator`; free with `tiles_destroy`.
@(private = "file")
tiles_clone :: proc(tiles: []string, allocator: runtime.Allocator) -> [dynamic]string {
	clone := make([dynamic]string, 0, len(tiles), allocator)
	for tile in tiles {
		append(&clone, strings.clone(tile, allocator))
	}
	return clone
}

// Frees the strings, which are from `allocator`, and their list.
@(private = "file")
tiles_destroy :: proc(tiles: ^[dynamic]string, allocator: runtime.Allocator) {
	for tile in tiles {
		delete(tile, allocator)
	}
	delete(tiles^)
	tiles^ = nil
}

// Bounds are equal as `lat_lng_bounds_equal` says, not by `==`.
@(private = "file")
bounds_equal :: proc(a, b: ^Maybe(Lat_Lng_Bounds)) -> bool {
	x, has_x := &a.?
	y, has_y := &b.?
	if has_x && has_y {
		return lat_lng_bounds_equal(x, y)
	}
	return has_x == has_y
}

// No tiles, zooms 0 to `DEFAULT_MAX_ZOOM`, no attribution, `.Xyz`, no encodings
// or bounds, not sparse. Its containers are made with `allocator`; free it with
// `tileset_destroy`.
@(require_results)
tileset_default :: proc(allocator := context.allocator) -> Tileset {
	return Tileset {
		tiles = make([dynamic]string, allocator),
		zoom_range = {max = DEFAULT_MAX_ZOOM},
		allocator = allocator,
	}
}

// Returns memory from `allocator`; free with `tileset_destroy`.
@(require_results)
tileset_clone :: proc(self: ^Tileset, allocator := context.allocator) -> Tileset {
	tileset := self^
	tileset.tiles = tiles_clone(self.tiles[:], allocator)
	tileset.attribution = strings.clone(self.attribution, allocator)
	tileset.allocator = allocator
	return tileset
}

@(require_results)
tileset_equal :: proc(a, b: ^Tileset) -> bool {
	return(
		slice.equal(a.tiles[:], b.tiles[:]) &&
		a.zoom_range == b.zoom_range &&
		a.attribution == b.attribution &&
		a.scheme == b.scheme &&
		a.raster_encoding == b.raster_encoding &&
		a.vector_encoding == b.vector_encoding &&
		bounds_equal(&a.bounds, &b.bounds) &&
		a.sparse == b.sparse \
	)
}

tileset_destroy :: proc(self: ^Tileset) {
	tiles_destroy(&self.tiles, self.allocator)
	delete(self.attribution, self.allocator)
	self^ = {}
}

// A tileset's members as a TileJSON document or a style source lists them, each optional, so
// that a style source's members can win over those of the TileJSON at its URL.
//
// The zero value with an `allocator` lists nothing. Free one with
// `partial_tileset_destroy`.
Partial_Tileset :: struct {
	tiles:           Maybe([dynamic]string), // Owned, with the strings.
	min_zoom:        Maybe(u8),
	max_zoom:        Maybe(u8),
	attribution:     Maybe(string), // Owned.
	scheme:          Maybe(Scheme),
	raster_encoding: Maybe(Raster_Encoding),
	vector_encoding: Maybe(Vector_Encoding),
	bounds:          Maybe(Lat_Lng_Bounds),
	sparse:          Maybe(bool),
	allocator:       runtime.Allocator,
}

// `self`'s members, with `fallback`'s in place of those `self` doesn't have.
// Takes ownership of `self` and `fallback`: the result keeps `self`'s
// allocator (`fallback`'s when `self` is a zero value without one), and the
// members it doesn't keep are freed.
@(require_results)
partial_tileset_or :: proc(self: Partial_Tileset, fallback: Partial_Tileset) -> Partial_Tileset {
	partial, fallback := self, fallback
	if partial.allocator.procedure == nil {
		// A zero value, which owns nothing.
		partial.allocator = fallback.allocator
	}
	moves := partial.allocator == fallback.allocator
	if tiles, ok := &fallback.tiles.?; ok && partial.tiles == nil {
		if moves {
			partial.tiles = tiles^
			fallback.tiles = nil
		} else {
			partial.tiles = tiles_clone(tiles[:], partial.allocator)
		}
	}
	if partial.min_zoom == nil {
		partial.min_zoom = fallback.min_zoom
	}
	if partial.max_zoom == nil {
		partial.max_zoom = fallback.max_zoom
	}
	if attribution, ok := fallback.attribution.?; ok && partial.attribution == nil {
		if moves {
			partial.attribution = attribution
			fallback.attribution = nil
		} else {
			partial.attribution = strings.clone(attribution, partial.allocator)
		}
	}
	if partial.scheme == nil {
		partial.scheme = fallback.scheme
	}
	if partial.raster_encoding == nil {
		partial.raster_encoding = fallback.raster_encoding
	}
	if partial.vector_encoding == nil {
		partial.vector_encoding = fallback.vector_encoding
	}
	if partial.bounds == nil {
		partial.bounds = fallback.bounds
	}
	if partial.sparse == nil {
		partial.sparse = fallback.sparse
	}
	partial_tileset_destroy(&fallback)
	return partial
}

// Returns memory from `allocator`; free with `partial_tileset_destroy`.
@(require_results)
partial_tileset_clone :: proc(self: ^Partial_Tileset, allocator := context.allocator) -> Partial_Tileset {
	partial := self^
	if tiles, ok := &self.tiles.?; ok {
		partial.tiles = tiles_clone(tiles[:], allocator)
	}
	if attribution, ok := self.attribution.?; ok {
		partial.attribution = strings.clone(attribution, allocator)
	}
	partial.allocator = allocator
	return partial
}

@(require_results)
partial_tileset_equal :: proc(a, b: ^Partial_Tileset) -> bool {
	a_tiles, a_has_tiles := a.tiles.?
	b_tiles, b_has_tiles := b.tiles.?
	return(
		a_has_tiles == b_has_tiles &&
		slice.equal(a_tiles[:], b_tiles[:]) &&
		a.min_zoom == b.min_zoom &&
		a.max_zoom == b.max_zoom &&
		a.attribution == b.attribution &&
		a.scheme == b.scheme &&
		a.raster_encoding == b.raster_encoding &&
		a.vector_encoding == b.vector_encoding &&
		bounds_equal(&a.bounds, &b.bounds) &&
		a.sparse == b.sparse \
	)
}

partial_tileset_destroy :: proc(self: ^Partial_Tileset) {
	if tiles, ok := &self.tiles.?; ok {
		tiles_destroy(tiles, self.allocator)
	}
	if attribution, ok := self.attribution.?; ok {
		delete(attribution, self.allocator)
	}
	self^ = {}
}

// The tileset, with `tileset_default`'s members in place of those it doesn't
// have. Takes ownership of `partial`; the tileset keeps its allocator, or
// `context.allocator` when `partial` is a zero value without one.
@(require_results)
tileset_from_partial_tileset :: proc(partial: Partial_Tileset) -> Tileset {
	allocator := partial.allocator
	if allocator.procedure == nil {
		// A zero value, which owns nothing.
		allocator = context.allocator
	}
	default_ := tileset_default(allocator)
	return Tileset {
		tiles = partial.tiles.? or_else default_.tiles,
		zoom_range = Range(u8) {
			min = partial.min_zoom.? or_else default_.zoom_range.min,
			max = partial.max_zoom.? or_else default_.zoom_range.max,
		},
		attribution = partial.attribution.? or_else "",
		scheme = partial.scheme.? or_else .Xyz,
		raster_encoding = partial.raster_encoding,
		vector_encoding = partial.vector_encoding,
		bounds = partial.bounds,
		sparse = partial.sparse.? or_else false,
		allocator = allocator,
	}
}
