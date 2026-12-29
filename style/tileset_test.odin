#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

tileset_tiles :: proc(tile: string, allocator := context.allocator) -> [dynamic]string {
	tiles := make([dynamic]string, allocator)
	append(&tiles, strings.clone(tile, allocator))
	return tiles
}

// Every member set.
full_partial_tileset :: proc(allocator := context.allocator) -> Partial_Tileset {
	return Partial_Tileset {
		tiles = tileset_tiles("own", allocator),
		min_zoom = u8(3),
		max_zoom = u8(9),
		attribution = strings.clone("mine", allocator),
		scheme = .Tms,
		raster_encoding = Raster_Encoding_Custom{1, 2, 3, 4},
		vector_encoding = .Mlt,
		bounds = LAT_LNG_BOUNDS_WORLD,
		sparse = true,
		allocator = allocator,
	}
}

@(test)
port__tileset__a_tileset_takes_the_defaults_of_members_it_lacks :: proc(t: ^testing.T) {
	testkit.begin(t)
	default_ := tileset_default()
	defer tileset_destroy(&default_)
	testing.expect_value(t, default_.zoom_range, Range(u8){0, DEFAULT_MAX_ZOOM})
	none := tileset_from_partial_tileset(Partial_Tileset{})
	defer tileset_destroy(&none)
	testing.expect(t, tileset_equal(&none, &default_))

	full := tileset_from_partial_tileset(full_partial_tileset())
	defer tileset_destroy(&full)
	testing.expect(t, len(full.tiles) == 1 && full.tiles[0] == "own" && full.attribution == "mine")
	testing.expect_value(t, full.zoom_range, Range(u8){3, 9})
	testing.expect(t, full.scheme == .Tms && full.vector_encoding == .Mlt && full.sparse)
	testing.expect(t, full.raster_encoding == Raster_Encoding(Raster_Encoding_Custom{1, 2, 3, 4}))
	testing.expect(t, !tileset_equal(&full, &default_))

	clone := tileset_clone(&full)
	defer tileset_destroy(&clone)
	testing.expect(t, tileset_equal(&clone, &full))
	clone.bounds = LAT_LNG_BOUNDS_INFINITE
	testing.expect(t, !tileset_equal(&clone, &full))
	clone.bounds = nil
	testing.expect(t, !tileset_equal(&clone, &full))
}

@(test)
port__tileset__or_takes_the_fallback_of_each_missing_member :: proc(t: ^testing.T) {
	testkit.begin(t)
	want := full_partial_tileset()
	defer partial_tileset_destroy(&want)

	// `self` wins, and `fallback`'s members are freed.
	fallback := Partial_Tileset {
		tiles       = tileset_tiles("other"),
		min_zoom    = u8(1),
		attribution = strings.clone("theirs"),
		scheme      = .Xyz,
		bounds      = LAT_LNG_BOUNDS_INFINITE,
		sparse      = false,
		allocator   = context.allocator,
	}
	wins := partial_tileset_or(partial_tileset_clone(&want), fallback)
	defer partial_tileset_destroy(&wins)
	testing.expect(t, partial_tileset_equal(&wins, &want))

	// `fallback` fills an empty `self`, with or without an allocator.
	filled := partial_tileset_or(Partial_Tileset{allocator = context.allocator}, partial_tileset_clone(&want))
	defer partial_tileset_destroy(&filled)
	testing.expect(t, partial_tileset_equal(&filled, &want))
	zero := partial_tileset_or(Partial_Tileset{}, partial_tileset_clone(&want))
	defer partial_tileset_destroy(&zero)
	testing.expect(t, partial_tileset_equal(&zero, &want))

	// Members of a `fallback` from another allocator are copied.
	other := partial_tileset_clone(&want, support.process_allocator())
	copied := partial_tileset_or(Partial_Tileset{allocator = context.allocator}, other)
	defer partial_tileset_destroy(&copied)
	testing.expect(t, partial_tileset_equal(&copied, &want))
	testing.expect(t, copied.allocator == context.allocator)

	copied.sparse = nil
	testing.expect(t, !partial_tileset_equal(&copied, &want))
}

// Every field of a tileset tells two apart.
@(test)
port__tileset__equality_reads_every_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, TILESET_SPARSE_REACH, 10)
	// The changed copies borrow the originals' memory.
	partial := full_partial_tileset()
	defer partial_tileset_destroy(&partial)
	partials: [9]Partial_Tileset
	for &changed in partials {
		changed = partial
	}
	partials[0].tiles = nil
	partials[1].min_zoom = u8(4)
	partials[2].max_zoom = u8(8)
	partials[3].attribution = "other"
	partials[4].scheme = .Xyz
	partials[5].raster_encoding = Raster_Encoding_Custom{1, 2, 3, 5}
	partials[6].vector_encoding = .Mapbox
	partials[7].bounds = nil
	partials[8].sparse = false
	for &changed, i in partials {
		testing.expectf(t, !partial_tileset_equal(&partial, &changed), "partial field %d", i)
	}
	other_tiles := tileset_tiles("other", context.temp_allocator)
	changed_tiles := partial
	changed_tiles.tiles = other_tiles
	testing.expect(t, !partial_tileset_equal(&partial, &changed_tiles))

	whole := tileset_from_partial_tileset(full_partial_tileset())
	defer tileset_destroy(&whole)
	wholes: [8]Tileset
	for &changed in wholes {
		changed = whole
	}
	wholes[0].tiles = other_tiles
	wholes[1].zoom_range.min = 4
	wholes[2].attribution = "other"
	wholes[3].scheme = .Xyz
	wholes[4].raster_encoding = Raster_Encoding_Terrarium{}
	wholes[5].vector_encoding = nil
	wholes[6].bounds = nil
	wholes[7].sparse = false
	for &changed, i in wholes {
		testing.expectf(t, !tileset_equal(&whole, &changed), "field %d", i)
	}
	testing.expect(t, tileset_equal(&whole, &whole) && partial_tileset_equal(&partial, &partial))
}
