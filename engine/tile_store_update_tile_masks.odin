package mln_engine

import mln_style "mln:style"
import "mln:support"

@(private = "file")
compute_tile_masks :: proc(
	root: mln_style.Canonical_Tile_ID,
	ref_: Unwrapped_Tile_ID,
	occluders: []Unwrapped_Tile_ID,
	parts: ^[dynamic]mln_style.Canonical_Tile_ID,
) {
	// If the reference or any of its children is occluded, we need to recurse.
	for id, i in occluders {
		if ref_ == id {
			// The current tile is masked out, so we don't need to add it to
			// the mask set.
			return
		}
		if unwrapped_tile_id_is_child_of(id, ref_) {
			// There's at least one child tile that is masked out, so
			// recursively descend.
			for child in unwrapped_tile_id_children(ref_) {
				compute_tile_masks(root, child, occluders[i:], parts)
			}
			return
		}
	}

	// We couldn't find a child, so it's definitely a masked part. Compute
	// the difference between the root tile ID and the reference tile ID,
	// since Tile_Mask elements are always relative.
	diff_z := ref_.canonical.z - root.z
	shift := u32(diff_z) & 31 // A zoom can be past 32.
	// Not `canonical_tile_id_make`, whose asserts a source's zoom past 32 would
	// reach.
	append(
		parts,
		mln_style.Canonical_Tile_ID {
			z = diff_z,
			x = ref_.canonical.x - (root.x << shift),
			y = ref_.canonical.y - (root.y << shift),
		},
	)
}

// Computes a `Tile_Mask` for each tile in `renderables` (sorted by id, each
// paired with whether it needs masking), writing results into `out`. The masks
// that `out` held are destroyed, and the parts of the new ones come from `out`'s
// allocator.
//
// A tile's mask describes the regions of the tile *not* covered by stricter
// descendants in `occluders` (sorted by id: every rendered tile that draws or
// shows empty, plus uncovered ideal regions). Tiles that need no mask receive
// `Tile_Mask_Whole`.
//
// Precondition: every tile in `renderables` that needs a mask is also
// present in `occluders`, so when all `occluders` share a single zoom level
// no occluder can be a strict descendant of any masked tile.
@(private)
update_tile_masks :: proc(
	renderables: []Cover_Scratch_Mask_Renderable,
	occluders: []Unwrapped_Tile_ID,
	out: ^[dynamic]Tile_Mask,
) {
	support.destroy_all(out[:], tile_mask_destroy)
	clear(out)
	reserve(out, len(renderables))

	// Fast path: when all occluders share a single zoom level (the common
	// steady-state frame), no occluder can be a strict descendant of any tile,
	// so every renderable tile draws whole with zero work.
	single_zoom := true
	for occ in occluders {
		if occ.canonical.z != occluders[0].canonical.z {
			single_zoom = false
			break
		}
	}
	if single_zoom {
		resize(out, len(renderables))
		return
	}

	for entry in renderables {
		id, needs_mask := entry.id, entry.needs_mask
		if !needs_mask {
			append(out, Tile_Mask_Whole{})
			continue
		}
		// Only occluders strictly after `id` in the same wrap can be children
		// of `id`, since `occluders` is sorted by `(wrap, z, x, y)`.
		start, end := 0, len(occluders)
		for start < end {
			middle := start + (end - start) / 2
			if unwrapped_tile_id_cmp(occluders[middle], id) != .Greater {
				start = middle + 1
			} else {
				end = middle
			}
		}
		rest := occluders[start:]
		children_end, high := 0, len(rest)
		for children_end < high {
			middle := children_end + (high - children_end) / 2
			if rest[middle].wrap == id.wrap {
				children_end = middle + 1
			} else {
				high = middle
			}
		}
		candidates := rest[:children_end]
		if len(candidates) == 0 {
			append(out, Tile_Mask_Whole{})
			continue
		}
		parts := make([dynamic]mln_style.Canonical_Tile_ID, out.allocator)
		compute_tile_masks(id.canonical, id, candidates, &parts)
		append(out, tile_mask_from_parts(parts))
	}
}
