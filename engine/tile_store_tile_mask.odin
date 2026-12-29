package mln_engine

import "core:slice"
import mln_style "mln:style"
import "mln:support"

// The parts of `Tile_Mask_Whole`.
@(private = "file", rodata)
whole_part := [1]mln_style.Canonical_Tile_ID{{z = 0, x = 0, y = 0}}

// The parts of a tile's extent that should be drawn,
// omitting sub-tiles covered by finer rendered tiles.
//
// Relative tile IDs live in the tile's own coordinate space (`0/0/0` is the
// whole tile). `Tile_Mask_Whole` and `Tile_Mask_Empty` allocate nothing; the
// list keeps the relative sub-tiles in sorted, deduplicated order.
//
// Free it with `tile_mask_destroy`.
Tile_Mask :: union #no_nil {
	// Draw the entire tile (`0/0/0`).
	Tile_Mask_Whole,
	// The entire tile is occluded by finer tiles; draw nothing.
	Tile_Mask_Empty,
	// Draw these sorted, deduplicated relative sub-tiles (neither empty nor
	// `[0/0/0]`).
	[dynamic]mln_style.Canonical_Tile_ID, // Owned.
}

Tile_Mask_Whole :: struct {}

Tile_Mask_Empty :: struct {}

// The variant's index, by which masks order and hash.
@(private = "file")
tile_mask_index :: proc(self: ^Tile_Mask) -> u64 {
	switch _ in self {
	case Tile_Mask_Whole:
		return 0
	case Tile_Mask_Empty:
		return 1
	case [dynamic]mln_style.Canonical_Tile_ID:
		return 2
	}
	return 0
}

// Returns memory from `allocator`; free it with `tile_mask_destroy`.
@(require_results)
tile_mask_clone :: proc(self: ^Tile_Mask, allocator := context.allocator) -> Tile_Mask {
	switch &mask in self {
	case Tile_Mask_Whole:
		return Tile_Mask_Whole{}
	case Tile_Mask_Empty:
		return Tile_Mask_Empty{}
	case [dynamic]mln_style.Canonical_Tile_ID:
		return slice.clone_to_dynamic(mask[:], allocator)
	}
	return {}
}

tile_mask_destroy :: proc(self: ^Tile_Mask) {
	if parts, ok := self.([dynamic]mln_style.Canonical_Tile_ID); ok {
		delete(parts)
	}
	self^ = {}
}

@(require_results)
tile_mask_equal :: proc(a, b: ^Tile_Mask) -> bool {
	return tile_mask_index(a) == tile_mask_index(b) && slice.equal(tile_mask_parts(a), tile_mask_parts(b))
}

// Whole, empty, then parts, which compare as lists.
@(require_results)
tile_mask_cmp :: proc(a, b: ^Tile_Mask) -> slice.Ordering {
	if ordering := slice.cmp(tile_mask_index(a), tile_mask_index(b)); ordering != .Equal {
		return ordering
	}
	a_parts, b_parts := tile_mask_parts(a), tile_mask_parts(b)
	for i in 0 ..< min(len(a_parts), len(b_parts)) {
		if ordering := mln_style.canonical_tile_id_cmp(a_parts[i], b_parts[i]); ordering != .Equal {
			return ordering
		}
	}
	return slice.cmp(len(a_parts), len(b_parts))
}

// Hashes the variant's index, then the parts' length and each id, into `h`.
tile_mask_hash :: proc(self: ^Tile_Mask, h: ^support.Hasher) {
	support.hasher_write_u64(h, tile_mask_index(self))
	if parts, ok := self.([dynamic]mln_style.Canonical_Tile_ID); ok {
		support.hasher_write_u64(h, u64(len(parts)))
		for id in parts {
			support.hasher_write_u8(h, id.z)
			support.hasher_write_u32(h, id.x)
			support.hasher_write_u32(h, id.y)
		}
	}
}

// Normalizes a collection of relative sub-tile IDs into a canonical
// `Tile_Mask`. Takes ownership of `parts`, which it sorts in place and frees
// where the mask is whole or empty.
@(require_results)
tile_mask_from_parts :: proc(parts: [dynamic]mln_style.Canonical_Tile_ID) -> Tile_Mask {
	parts := parts
	if len(parts) == 0 {
		delete(parts)
		return Tile_Mask_Empty{}
	}
	support.sort_unstable_by_cmp(parts[:], mln_style.canonical_tile_id_cmp)
	resize(&parts, len(slice.unique(parts[:])))
	if slice.equal(parts[:], whole_part[:]) {
		delete(parts)
		return Tile_Mask_Whole{}
	}
	return parts
}

// Whether this mask keeps the tile's whole extent (`0/0/0`).
@(require_results)
tile_mask_is_whole :: proc(self: ^Tile_Mask) -> bool {
	_, whole := self.(Tile_Mask_Whole)
	return whole
}

// Whether this mask draws nothing at all.
@(require_results)
tile_mask_is_empty :: proc(self: ^Tile_Mask) -> bool {
	_, empty := self.(Tile_Mask_Empty)
	return empty
}

// The relative sub-tiles kept by this mask (`[0/0/0]` for a whole mask, none
// for an empty one, or the sorted sub-tiles). Borrowed: valid while `self`
// lives.
@(require_results)
tile_mask_parts :: proc(self: ^Tile_Mask) -> []mln_style.Canonical_Tile_ID {
	switch &mask in self {
	case Tile_Mask_Whole:
		return whole_part[:]
	case Tile_Mask_Empty:
		return nil
	case [dynamic]mln_style.Canonical_Tile_ID:
		return mask[:]
	}
	return nil
}

// Deterministic 64-bit stamp for cache/drape invalidation: `0` for a whole
// mask, `1` for an empty one, and a 63-bit FNV-1a hash with the high bit
// set for parts so partial masks never collide with those two
// without mutable generation counters.
@(private, require_results)
tile_mask_stamp :: proc(self: ^Tile_Mask) -> u64 {
	switch &mask in self {
	case Tile_Mask_Whole:
		return 0
	case Tile_Mask_Empty:
		return 1
	case [dynamic]mln_style.Canonical_Tile_ID:
		// FNV-1a over the canonical sorted sub-tile IDs.
		hash_: u64 = 0xcbf2_9ce4_8422_2325
		for id in mask {
			hash_ = (hash_ ~ u64(id.z)) * 0x0100_0000_01b3
			// Little-endian bytes.
			for coordinate in ([2]u32{id.x, id.y}) {
				for shift := uint(0); shift < 32; shift += 8 {
					hash_ = (hash_ ~ u64(u8(coordinate >> shift))) * 0x0100_0000_01b3
				}
			}
		}
		return hash_ | (1 << 63)
	}
	return 0
}

// `tile_mask_from_parts` of a copy of `items`. Returns memory from `allocator`;
// free it with `tile_mask_destroy`.
@(require_results)
tile_mask_from_iter :: proc(items: []mln_style.Canonical_Tile_ID, allocator := context.allocator) -> Tile_Mask {
	return tile_mask_from_parts(slice.clone_to_dynamic(items, allocator))
}
