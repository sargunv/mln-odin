package mln_builtins

import "core:math"
import mln_engine "mln:engine"
import mln_style "mln:style"

// A ground stencil can't clip a roof or a ribbon that is projected away from its
// footprint. The fragments' tile coordinates, before translation, are tested
// against the same uncovered cells in the color, depth and shadow passes.

// What one draw of a masked tile clips its fragments to: a part of the tile, and
// in it the cells of a 16 by 16 grid.
@(private)
Tile_Clip :: struct {
	// The origin and scale that take the part into [0, EXTENT) on both axes.
	part: [4]f32,
	// A bit for each cell that draws, from the least x and y: a row is 16 bits,
	// and a word two rows.
	mask: [2][4]u32,
}

@(private)
TILE_CLIP_WHOLE :: Tile_Clip {
	part = {0.0, 0.0, 1.0, 1.0},
	mask = max(u32),
}

// The origin and scale that take a relative sub-tile into [0, EXTENT) on both
// axes.
@(private = "file", require_results)
tile_part_of :: proc(part: mln_style.Canonical_Tile_ID) -> [4]f32 {
	scale := f32(u64(1) << part.z)
	size := f32(mln_style.EXTENT) / scale
	return {f32(part.x) * size, f32(part.y) * size, scale, scale}
}

// The clips of the draws that cover the parts of `mask`: one for all the parts
// down to four levels under the tile, whose cells the grid holds, and one of its
// own for each part under those. Returns memory from `allocator`.
@(private, require_results)
tile_clips_of :: proc(mask: ^mln_engine.Tile_Mask, allocator := context.temp_allocator) -> []Tile_Clip {
	if mln_engine.tile_mask_is_empty(mask) {
		return nil
	}
	if mln_engine.tile_mask_is_whole(mask) {
		clips := make([]Tile_Clip, 1, allocator)
		clips[0] = TILE_CLIP_WHOLE
		return clips
	}
	GRID_LEVELS :: 4
	clips := make([dynamic]Tile_Clip, 0, 1, allocator)
	grid := Tile_Clip {
		part = TILE_CLIP_WHOLE.part,
	}
	has_grid := false
	for part in mln_engine.tile_mask_parts(mask) {
		if part.z > GRID_LEVELS {
			clip := TILE_CLIP_WHOLE
			clip.part = tile_part_of(part)
			append(&clips, clip)
			continue
		}
		side := u32(1) << part.z
		if part.x >= side || part.y >= side {
			continue
		}
		shift := u32(GRID_LEVELS - part.z)
		span := u32(1) << shift
		x, y := u32(part.x) << shift, u32(part.y) << shift
		row := ((u32(1) << span) - 1) << x
		for cy in y ..< y + span {
			word := cy >> 1
			grid.mask[word >> 2][word & 3] |= row << ((cy & 1) * 16)
		}
		has_grid = true
	}
	if has_grid {
		append(&clips, grid)
	}
	return clips[:]
}

// Bounds in tile units, which hold their low edges and not their high ones.
@(private)
Tile_Bounds :: struct {
	low:  [2]f64,
	high: [2]f64,
}

@(private)
TILE_BOUNDS :: Tile_Bounds {
	high = {f64(mln_style.EXTENT), f64(mln_style.EXTENT)},
}

// The bounds of `part`, a relative sub-tile.
@(private, require_results)
tile_bounds_of :: proc(part: mln_style.Canonical_Tile_ID) -> Tile_Bounds {
	side := f64(mln_style.EXTENT) / f64(u64(1) << part.z)
	low := [2]f64{f64(part.x), f64(part.y)} * side
	return {low, low + side}
}

@(private, require_results)
tile_bounds_contains :: proc(self: Tile_Bounds, p: [2]f64) -> bool {
	at := p + 1e-8
	return at.x >= self.low.x && at.y >= self.low.y && at.x < self.high.x && at.y < self.high.y
}

// Clips `polygon`, whose vertices are where `at` says on each axis, to the
// finite sides of `bounds`. Both arrays are Owned by the caller, and `scratch`
// holds nothing between calls.
@(private)
tile_bounds_clip :: proc(
	bounds: Tile_Bounds,
	polygon, scratch: ^[dynamic]$V,
	$at: proc(vertex: V, axis: int) -> f64,
	$lerp: proc(a, b: V, t: f64) -> V,
) {
	for axis in 0 ..< 2 {
		if !math.is_inf(bounds.low[axis]) {
			clip_face(polygon, scratch, {axis = axis, sign = 1.0, limit = bounds.low[axis]}, at, lerp)
		}
		if !math.is_inf(bounds.high[axis]) {
			// What only touches the far edge belongs to the next tile.
			past := true
			for v in polygon {
				past &&= at(v, axis) >= bounds.high[axis]
			}
			if past {
				clear(polygon)
				return
			}
			clip_face(polygon, scratch, {axis = axis, sign = -1.0, limit = bounds.high[axis]}, at, lerp)
		}
	}
}

// The side of a plane that a clip keeps: where `sign` times the vertex's value
// past `limit` isn't negative.
@(private)
Clip_Side :: struct {
	axis:  int, // Which of the vertex's values, where it has several.
	sign:  f64,
	limit: f64,
}

// Clips a projected face to `side`, by the values that `at` gives, before the
// perspective divide. Both arrays are Owned by the caller, and `scratch` holds
// nothing between calls.
@(private)
clip_face :: proc(
	polygon, scratch: ^[dynamic]$V,
	side: Clip_Side,
	$at: proc(vertex: V, axis: int) -> f64,
	$lerp: proc(a, b: V, t: f64) -> V,
) {
	if len(polygon) == 0 {
		return
	}
	inside := true
	for v in polygon {
		inside &&= side.sign * (at(v, side.axis) - side.limit) >= 0.0
	}
	if inside {
		return
	}
	clear(scratch)
	a := polygon[len(polygon) - 1]
	for b in polygon {
		from := side.sign * (at(a, side.axis) - side.limit)
		to := side.sign * (at(b, side.axis) - side.limit)
		if (from >= 0.0) != (to >= 0.0) {
			append(scratch, lerp(a, b, from / (from - to)))
		}
		if to >= 0.0 {
			append(scratch, b)
		}
		a = b
	}
	polygon^, scratch^ = scratch^, polygon^
}

// Each language's test that a fragment lies in the cells that its draw covers
// (`Tile_Clip`). Both edges shift by 0.01 pixel to break ties at seams. The word
// of a cell is picked without an index into a vector that isn't constant.
@(private)
TILE_COVERAGE_CLIP_WGSL :: `
    {
        let tile_at = in.v_tile_at + fwidth(in.v_tile_at) * 0.01;
        if (any(tile_at < vec2<f32>(0.0)) || any(tile_at >= vec2<f32>(8192.0))) {
            discard;
        }
        let cx = min(u32(tile_at.x * (16.0 / 8192.0)), 15u);
        let cy = min(u32(tile_at.y * (16.0 / 8192.0)), 15u);
        let w = cy >> 1u;
        let tile_mask_idx = globalIndex.value;
        let v = select(drawableVector[tile_mask_idx].tile_mask_0, drawableVector[tile_mask_idx].tile_mask_1, (w & 4u) != 0u);
        let pair = select(v.xy, v.zw, (w & 2u) != 0u);
        let word = select(pair.x, pair.y, (w & 1u) != 0u);
        if ((word & (1u << (((cy & 1u) << 4u) | cx))) == 0u) {
            discard;
        }
    }
`

@(private)
TILE_COVERAGE_CLIP_GLSL :: `
    {
        highp vec2 tile_at = v_tile_at + fwidth(v_tile_at) * 0.01;
        if (any(lessThan(tile_at, vec2(0.0))) || any(greaterThanEqual(tile_at, vec2(8192.0)))) {
            discard;
        }
        highp uint cx = min(uint(tile_at.x * (16.0 / 8192.0)), 15u);
        highp uint cy = min(uint(tile_at.y * (16.0 / 8192.0)), 15u);
        highp uint w = cy >> 1u;
        highp uvec4 v = (w & 4u) != 0u ? MLN_drawableVector_tile_mask_1 : MLN_drawableVector_tile_mask_0;
        highp uvec2 pair = (w & 2u) != 0u ? v.zw : v.xy;
        highp uint word = (w & 1u) != 0u ? pair.y : pair.x;
        if ((word & (1u << (((cy & 1u) << 4u) | cx))) == 0u) {
            discard;
        }
    }
`

@(private)
TILE_COVERAGE_CLIP_MSL :: `
    {
        const float2 tile_at = in.tile_at + fwidth(in.tile_at) * 0.01;
        if (any(tile_at < 0.0) || any(tile_at >= 8192.0)) {
            discard_fragment();
        }
        const uint cx = min(uint(tile_at.x * (16.0 / 8192.0)), 15u);
        const uint cy = min(uint(tile_at.y * (16.0 / 8192.0)), 15u);
        const uint w = cy >> 1u;
        const uint4 v = (w & 4u) != 0u ? drawableVector[uboIndex].tile_mask_1 : drawableVector[uboIndex].tile_mask_0;
        const uint2 pair = (w & 2u) != 0u ? v.zw : v.xy;
        const uint word = (w & 1u) != 0u ? pair.y : pair.x;
        if ((word & (1u << (((cy & 1u) << 4u) | cx))) == 0u) {
            discard_fragment();
        }
    }
`

@(private)
TILE_COVERAGE_CLIP_HLSL :: `
    {
        float2 tile_at = input.tile_at + fwidth(input.tile_at) * 0.01;
        if (any(tile_at < 0.0) || any(tile_at >= 8192.0)) {
            discard;
        }
        uint cx = min(uint(tile_at.x * (16.0 / 8192.0)), 15u);
        uint cy = min(uint(tile_at.y * (16.0 / 8192.0)), 15u);
        uint w = cy >> 1u;
        uint4 v = (w & 4u) != 0u ? drawableVector[ubo_index].tile_mask_1 : drawableVector[ubo_index].tile_mask_0;
        uint2 pair = (w & 2u) != 0u ? v.zw : v.xy;
        uint word = (w & 1u) != 0u ? pair.y : pair.x;
        if ((word & (1u << (((cy & 1u) << 4u) | cx))) == 0u) {
            discard;
        }
    }
`
