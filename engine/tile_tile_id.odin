package mln_engine

import "core:c/libc"
import "core:fmt"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// Integer arithmetic wraps, as `mln_style.Canonical_Tile_ID`'s does
// (style/tile_id.odin), and `unwrapped_tile_id_make` clamps.
//
// The `_cmp` procs compare fields in declaration order.

// A canonical tile at an overscaled layout zoom, without a world copy (`wrap`).
// Tiles in the tile store, worker jobs, and origins are keyed by `Data_Tile_ID`
// so all world copies of a canonical tile share fetching, decoding, layout,
// and GPU bucket buffers.
// derive(Wire)
Data_Tile_ID :: struct {
	overscaled_z: u8,
	canonical:    mln_style.Canonical_Tile_ID,
}

@(require_results)
data_tile_id_cmp :: proc(a, b: Data_Tile_ID) -> slice.Ordering {
	if order := slice.cmp(a.overscaled_z, b.overscaled_z); order != .Equal {
		return order
	}
	return mln_style.canonical_tile_id_cmp(a.canonical, b.canonical)
}

// The tile `canonical` at `overscaled_z`, or at its own zoom where that is
// larger.
@(require_results)
data_tile_id_make :: proc(overscaled_z: u8, canonical: mln_style.Canonical_Tile_ID) -> Data_Tile_ID {
	return {overscaled_z = max(overscaled_z, canonical.z), canonical = canonical}
}

// A tile whose `canonical` coordinates are valid and whose `overscaled_z`
// is at least the canonical zoom. The error lives in temp memory.
data_tile_id_try_make :: proc(
	overscaled_z: u8,
	canonical: mln_style.Canonical_Tile_ID,
) -> (
	id: Data_Tile_ID,
	err: mln_style.Error,
) {
	valid := mln_style.canonical_tile_id_make_checked(canonical.z, canonical.x, canonical.y) or_return
	if overscaled_z < valid.z {
		return {}, mln_style.error_invalid_argumentf("overscaled zoom %d must be at least canonical zoom %d", overscaled_z, valid.z)
	}
	return {overscaled_z = overscaled_z, canonical = valid}, nil
}

@(private, require_results)
data_tile_id_with_zxy :: proc(overscaled_z: u8, z: u8, x, y: u32) -> Data_Tile_ID {
	return data_tile_id_make(overscaled_z, mln_style.canonical_tile_id_make(z, x, y))
}

@(require_results)
data_tile_id_from_zxy :: proc(z: u8, x, y: u32) -> Data_Tile_ID {
	return {overscaled_z = z, canonical = mln_style.canonical_tile_id_make(z, x, y)}
}

@(require_results)
data_tile_id_overscale_factor :: proc(id: Data_Tile_ID) -> u32 {
	// The shift is modulo 32: the difference can be negative or past 31.
	return u32(1) << (u32(i32(id.overscaled_z) - i32(id.canonical.z)) & 31)
}

@(require_results)
data_tile_id_is_child_of :: proc(id: Data_Tile_ID, rhs: Data_Tile_ID) -> bool {
	return(
		id.overscaled_z > rhs.overscaled_z &&
		(id.canonical == rhs.canonical || mln_style.canonical_tile_id_is_child_of(id.canonical, rhs.canonical)) \
	)
}

@(require_results)
data_tile_id_scaled_to :: proc(id: Data_Tile_ID, z: u8) -> Data_Tile_ID {
	if z >= id.canonical.z {
		return data_tile_id_make(z, id.canonical)
	}
	// Not `mln_style.canonical_tile_id_scaled_to`, which asserts that a zoom is
	// at most 32: a source's `maxzoom`, and so a tile's zoom, can be past that.
	shift := u32(id.canonical.z - z)
	canonical := mln_style.Canonical_Tile_ID {
		z = z,
		x = id.canonical.x >> shift if shift < 32 else 0,
		y = id.canonical.y >> shift if shift < 32 else 0,
	}
	return data_tile_id_make(z, canonical)
}

@(require_results)
data_tile_id_unwrap_to :: proc(id: Data_Tile_ID, wrap: i16) -> Overscaled_Tile_ID {
	return {overscaled_z = id.overscaled_z, wrap = wrap, canonical = id.canonical}
}

// The tile at its own zoom.
@(require_results)
data_tile_id_from_canonical_tile_id :: proc(canonical: mln_style.Canonical_Tile_ID) -> Data_Tile_ID {
	return {overscaled_z = canonical.z, canonical = canonical}
}

// `z/x/y=>overscaled_z`.
data_tile_id_format :: proc(b: ^strings.Builder, id: Data_Tile_ID) {
	mln_style.canonical_tile_id_format(b, id.canonical)
	fmt.sbprintf(b, "=>%d", id.overscaled_z)
}

// Has integer z/x/y coordinates. `overscaled_z` describes the zoom level
// this tile is intended to represent, e.g. when parsing data. z is never
// larger than the source's maxzoom.
// derive(Wire)
Overscaled_Tile_ID :: struct {
	overscaled_z: u8,
	wrap:         i16,
	canonical:    mln_style.Canonical_Tile_ID,
}

@(require_results)
overscaled_tile_id_cmp :: proc(a, b: Overscaled_Tile_ID) -> slice.Ordering {
	if order := slice.cmp(a.overscaled_z, b.overscaled_z); order != .Equal {
		return order
	}
	if order := slice.cmp(a.wrap, b.wrap); order != .Equal {
		return order
	}
	return mln_style.canonical_tile_id_cmp(a.canonical, b.canonical)
}

// The tile `canonical` at `overscaled_z`, which must be at least its zoom.
@(require_results)
overscaled_tile_id_make :: proc(
	overscaled_z: u8,
	wrap: i16,
	canonical: mln_style.Canonical_Tile_ID,
) -> Overscaled_Tile_ID {
	assert(overscaled_z >= canonical.z)
	return {overscaled_z = overscaled_z, wrap = wrap, canonical = canonical}
}

// A tile whose `overscaled_z` is at least the canonical zoom. The error lives
// in temp memory.
overscaled_tile_id_try_make :: proc(
	overscaled_z: u8,
	wrap: i16,
	canonical: mln_style.Canonical_Tile_ID,
) -> (
	id: Overscaled_Tile_ID,
	err: mln_style.Error,
) {
	data_id := data_tile_id_try_make(overscaled_z, canonical) or_return
	return data_tile_id_unwrap_to(data_id, wrap), nil
}

@(require_results)
overscaled_tile_id_with_zxy :: proc(overscaled_z: u8, wrap: i16, z: u8, x, y: u32) -> Overscaled_Tile_ID {
	return overscaled_tile_id_make(overscaled_z, wrap, mln_style.canonical_tile_id_make(z, x, y))
}

@(require_results)
overscaled_tile_id_from_zxy :: proc(z: u8, x, y: u32) -> Overscaled_Tile_ID {
	return {overscaled_z = z, canonical = mln_style.canonical_tile_id_make(z, x, y)}
}

@(require_results)
overscaled_tile_id_overscale_factor :: proc(id: Overscaled_Tile_ID) -> u32 {
	return data_tile_id_overscale_factor(overscaled_tile_id_data_id(id))
}

@(require_results)
overscaled_tile_id_is_child_of :: proc(id: Overscaled_Tile_ID, rhs: Overscaled_Tile_ID) -> bool {
	return(
		id.wrap == rhs.wrap &&
		data_tile_id_is_child_of(overscaled_tile_id_data_id(id), overscaled_tile_id_data_id(rhs)) \
	)
}

@(require_results)
overscaled_tile_id_scaled_to :: proc(id: Overscaled_Tile_ID, z: u8) -> Overscaled_Tile_ID {
	return data_tile_id_unwrap_to(data_tile_id_scaled_to(overscaled_tile_id_data_id(id), z), id.wrap)
}

@(require_results)
overscaled_tile_id_to_unwrapped :: proc(id: Overscaled_Tile_ID) -> Unwrapped_Tile_ID {
	return {id.wrap, id.canonical}
}

@(require_results)
overscaled_tile_id_unwrap_to :: proc(id: Overscaled_Tile_ID, new_wrap: i16) -> Overscaled_Tile_ID {
	return overscaled_tile_id_make(id.overscaled_z, new_wrap, id.canonical)
}

// This tile shifted east by `wrap_delta` world copies.
@(require_results)
overscaled_tile_id_shifted :: proc(id: Overscaled_Tile_ID, wrap_delta: i16) -> Overscaled_Tile_ID {
	return {overscaled_z = id.overscaled_z, wrap = id.wrap + wrap_delta, canonical = id.canonical}
}

// The wrap-free tile identity in the tile store.
@(require_results)
overscaled_tile_id_data_id :: proc(id: Overscaled_Tile_ID) -> Data_Tile_ID {
	return data_tile_id_make(id.overscaled_z, id.canonical)
}

// The tile at its own zoom, in the world copy 0.
@(require_results)
overscaled_tile_id_from_canonical_tile_id :: proc(canonical: mln_style.Canonical_Tile_ID) -> Overscaled_Tile_ID {
	return overscaled_tile_id_make(canonical.z, 0, canonical)
}

// `z/x/y=>overscaled_z` (or `z/x/y+wrap=>overscaled_z` when `wrap != 0`).
overscaled_tile_id_format :: proc(b: ^strings.Builder, id: Overscaled_Tile_ID) {
	if id.wrap == 0 {
		data_tile_id_format(b, overscaled_tile_id_data_id(id))
	} else {
		mln_style.canonical_tile_id_format(b, id.canonical)
		fmt.sbprintf(b, "%+d=>%d", id.wrap, id.overscaled_z)
	}
}

// Has integer z/x/y coordinates. `wrap` describes tiles that are left/right
// of the main tile pyramid, e.g. when wrapping the world. Used for describing
// what position tiles are getting rendered at (= calc the matrix). z is
// never larger than the source's maxzoom.
Unwrapped_Tile_ID :: struct {
	wrap:      i16,
	canonical: mln_style.Canonical_Tile_ID,
}

@(require_results)
unwrapped_tile_id_cmp :: proc(a, b: Unwrapped_Tile_ID) -> slice.Ordering {
	if order := slice.cmp(a.wrap, b.wrap); order != .Equal {
		return order
	}
	return mln_style.canonical_tile_id_cmp(a.canonical, b.canonical)
}

// The tile at column `x` of the row of worlds at zoom `z`, in the world copy
// that holds it, with `y` clamped to the world's rows. A column more world
// copies away than an `i16` counts lands in the farthest copy it counts.
@(require_results)
unwrapped_tile_id_make :: proc(z: u8, x, y: i64) -> Unwrapped_Tile_ID {
	dim := i64(1) << (u32(z) & 63) // A zoom can be past 63.
	wrap := i16(clamp(support.div_euclid(x, dim), i64(min(i16)), i64(max(i16))))
	canonical_x := u32(support.rem_euclid(x, dim))
	canonical_y := u32(clamp(y, 0, dim - 1))
	return {wrap = wrap, canonical = mln_style.canonical_tile_id_make(z, canonical_x, canonical_y)}
}

@(private, require_results)
unwrapped_tile_id_is_child_of :: proc(id: Unwrapped_Tile_ID, parent: Unwrapped_Tile_ID) -> bool {
	return id.wrap == parent.wrap && mln_style.canonical_tile_id_is_child_of(id.canonical, parent.canonical)
}

@(private, require_results)
unwrapped_tile_id_children :: proc(id: Unwrapped_Tile_ID) -> [4]Unwrapped_Tile_ID {
	// Not `mln_style.canonical_tile_id_make`, whose asserts a source's zoom
	// past 32 would reach.
	child_z := id.canonical.z + 1
	child_x := id.canonical.x * 2
	child_y := id.canonical.y * 2
	return {
		{id.wrap, {z = child_z, x = child_x, y = child_y}},
		{id.wrap, {z = child_z, x = child_x, y = child_y + 1}},
		{id.wrap, {z = child_z, x = child_x + 1, y = child_y}},
		{id.wrap, {z = child_z, x = child_x + 1, y = child_y + 1}},
	}
}

// This tile at `overscaled_z`, which must be at least its zoom.
@(require_results)
unwrapped_tile_id_overscale_to :: proc(id: Unwrapped_Tile_ID, overscaled_z: u8) -> Overscaled_Tile_ID {
	assert(overscaled_z >= id.canonical.z)
	return overscaled_tile_id_make(overscaled_z, id.wrap, id.canonical)
}

@(require_results)
unwrapped_tile_id_pixels_to_tile_units :: proc(id: Unwrapped_Tile_ID, pixel_value: f32, zoom: f32) -> f32 {
	return pixel_value * (f32(mln_style.EXTENT) / (f32(mln_style.TILE_SIZE) * libc.exp2f(zoom - f32(id.canonical.z))))
}

// This tile shifted east by `wrap_delta` world copies.
@(require_results)
unwrapped_tile_id_shifted :: proc(id: Unwrapped_Tile_ID, wrap_delta: i16) -> Unwrapped_Tile_ID {
	return {id.wrap + wrap_delta, id.canonical}
}

// `z/x/y+wrap` (or `z/x/y-wrap`).
unwrapped_tile_id_format :: proc(b: ^strings.Builder, id: Unwrapped_Tile_ID) {
	mln_style.canonical_tile_id_format(b, id.canonical)
	fmt.sbprintf(b, "%+d", id.wrap)
}
