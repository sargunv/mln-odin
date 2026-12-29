package mln_style

import "core:fmt"
import "core:slice"
import "core:strings"

// The canonical tile id: a tile of the tile pyramid, by zoom level and
// column and row.

// Arithmetic on the coordinates wraps, and shifts mask their count, so an id
// outside the pyramid gives a wrong id rather than a crash;
// `canonical_tile_id_make` checks the id when asserts are on.

// Has integer z/x/y coordinates. All tiles must be derived from 0/0/0 (no
// tiles outside of the main tile pyramid). Used for requesting data;
// represents data tiles that exist out there. z is never larger than the
// source's maxzoom.
// derive(Wire)
Canonical_Tile_ID :: struct {
	z: u8,
	x: u32,
	y: u32,
}

// Orders by z, then x, then y.
@(require_results)
canonical_tile_id_cmp :: proc(a, b: Canonical_Tile_ID) -> slice.Ordering {
	if order := slice.cmp(a.z, b.z); order != .Equal {
		return order
	}
	if order := slice.cmp(a.x, b.x); order != .Equal {
		return order
	}
	return slice.cmp(a.y, b.y)
}

@(require_results)
canonical_tile_id_make :: proc(z: u8, x, y: u32) -> Canonical_Tile_ID {
	assert(z <= 32)
	assert(u64(x) < (u64(1) << z))
	assert(u64(y) < (u64(1) << z))
	return Canonical_Tile_ID{z = z, x = x, y = y}
}

// The tile at zoom `z` (at most 32) with `x` and `y` below `2^z`. The error
// lives in temp memory.
canonical_tile_id_make_checked :: proc(z: u8, x, y: u32) -> (id: Canonical_Tile_ID, err: Error) {
	if z > 32 {
		return {}, error_invalid_argumentf("tile zoom %d exceeds maximum 32", z)
	}
	if u64(x) >= u64(1) << z || u64(y) >= u64(1) << z {
		return {}, error_invalid_argumentf("tile coordinates (%d, %d) out of range for zoom %d", x, y, z)
	}
	return Canonical_Tile_ID{z = z, x = x, y = y}, nil
}

@(require_results)
canonical_tile_id_is_child_of :: proc(id: Canonical_Tile_ID, parent: Canonical_Tile_ID) -> bool {
	if parent.z >= id.z {
		return false
	}
	shift := u32(id.z - parent.z)
	return parent.x == shifted_up(id.x, shift) && parent.y == shifted_up(id.y, shift)
}

// The tile at zoom level `target_z` that holds this one, or the
// top-left of the tiles this one holds there.
@(require_results)
canonical_tile_id_scaled_to :: proc(id: Canonical_Tile_ID, target_z: u8) -> Canonical_Tile_ID {
	if target_z <= id.z {
		// parent or same
		shift := u32(id.z - target_z)
		return canonical_tile_id_make(target_z, shifted_up(id.x, shift), shifted_up(id.y, shift))
	}
	// child
	shift := u32(i32(target_z) - i32(id.z)) & 31 // masked: an id outside the pyramid gives a wrong id, not a crash
	return canonical_tile_id_make(target_z, id.x << shift, id.y << shift)
}

@(require_results)
canonical_tile_id_children :: proc(id: Canonical_Tile_ID) -> [4]Canonical_Tile_ID {
	child_z := id.z + 1
	child_x := id.x * 2
	child_y := id.y * 2
	return {
		canonical_tile_id_make(child_z, child_x, child_y),
		canonical_tile_id_make(child_z, child_x, child_y + 1),
		canonical_tile_id_make(child_z, child_x + 1, child_y),
		canonical_tile_id_make(child_z, child_x + 1, child_y + 1),
	}
}

// A coordinate `shift` zooms up. A zoom 32 tile is 32 zooms below 0/0/0,
// which a `u32` can't shift by.
@(private = "file")
shifted_up :: proc(coordinate: u32, shift: u32) -> u32 {
	return coordinate >> shift if shift < 32 else 0
}

// Writes `z/x/y`.
canonical_tile_id_format :: proc(b: ^strings.Builder, id: Canonical_Tile_ID) {
	fmt.sbprintf(b, "%d/%d/%d", id.z, id.x, id.y)
}
