package mln_builtins

import "core:math"
import mln_style "mln:style"

// A ground stencil can't clip a roof or a ribbon that is projected away from its
// footprint. The fragments' tile coordinates, before translation, are tested
// against the same uncovered part in the color, depth and shadow passes.

// The origin and scale that take a relative sub-tile into [0, EXTENT) on both
// axes.
@(private, require_results)
tile_part_of :: proc(part: mln_style.Canonical_Tile_ID) -> [4]f32 {
	scale := f32(u64(1) << part.z)
	size := f32(mln_style.EXTENT) / scale
	return {f32(part.x) * size, f32(part.y) * size, scale, scale}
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

// Each language's test that a fragment lies in the part that its draw covers.
// Both edges shift by 0.01 pixel to break ties at seams.
@(private)
TILE_COVERAGE_CLIP_WGSL :: `
    let tile_at = in.v_tile_at + fwidth(in.v_tile_at) * 0.01;
    if (any(tile_at < vec2<f32>(0.0)) || any(tile_at >= vec2<f32>(8192.0))) {
        discard;
    }
`

@(private)
TILE_COVERAGE_CLIP_GLSL :: `
    highp vec2 tile_at = v_tile_at + fwidth(v_tile_at) * 0.01;
    if (any(lessThan(tile_at, vec2(0.0))) || any(greaterThanEqual(tile_at, vec2(8192.0)))) {
        discard;
    }
`

@(private)
TILE_COVERAGE_CLIP_MSL :: `
    const float2 tile_at = in.tile_at + fwidth(in.tile_at) * 0.01;
    if (any(tile_at < 0.0) || any(tile_at >= 8192.0)) {
        discard_fragment();
    }
`

@(private)
TILE_COVERAGE_CLIP_HLSL :: `
    float2 tile_at = input.tile_at + fwidth(input.tile_at) * 0.01;
    if (any(tile_at < 0.0) || any(tile_at >= 8192.0)) {
        discard;
    }
`
