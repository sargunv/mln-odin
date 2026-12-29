package mln_engine

import "core:math"
import mln_style "mln:style"
import "mln:support"

// The height rule of raster-dem sources: how a DEM texel decodes to meters
// (`dem_unpack_decode`) and how terrain reads a height between texels
// (`sample`), which it does at its mesh's vertices.
//
// The shaders spell out the same `f32` operations in the same order, but a
// shader compiler may fuse or reorder them. So the GPU's heights match the
// CPU's to within a few ulp of the decode's largest intermediate: about a
// centimeter for Terrarium, whose sums are near 2^23. `mln_builtins`'s
// conformance case `terrain_heights` checks each backend.
//
// A DEM tile of `dim` pixels a side sits behind a two-texel border: pixel
// `i` is texel `i + 2`, and covers the cell centred at `(i + 0.5) / dim`.

TERRAIN_RGB_MAXZOOM :: u8(15)

// How a DEM's texels decode: `(r·w0 + g·w1 + b·w2 + base) · scale`, over
// channels from 0 to 255. Mapbox's and Terrarium's sums are integers below
// 2^24, exact in `f32`.
Dem_Unpack :: struct {
	weights: [3]f32,
	base:    f32,
	scale:   f32,
}

// The decode of `encoding`.
@(require_results)
dem_unpack_of :: proc(encoding: mln_style.Raster_Encoding) -> Dem_Unpack {
	WEIGHTS :: [3]f32{65536.0, 256.0, 1.0}
	switch e in encoding {
	case mln_style.Raster_Encoding_Mapbox:
		return {weights = WEIGHTS, base = -100_000.0, scale = 0.1}
	case mln_style.Raster_Encoding_Terrarium:
		return {weights = WEIGHTS, base = -8_388_608.0, scale = 1.0 / 256.0}
	case mln_style.Raster_Encoding_Custom:
		return {weights = {e.red_factor, e.green_factor, e.blue_factor}, base = -e.base_shift, scale = 1.0}
	}
	return {}
}

// The height in meters of an RGBA `texel`; alpha is ignored.
@(require_results)
dem_unpack_decode :: proc(self: ^Dem_Unpack, texel: [4]u8) -> f32 {
	r, g, b := f32(texel.r), f32(texel.g), f32(texel.b)
	w := self.weights
	return (r * w[0] + g * w[1] + b * w[2] + self.base) * self.scale
}

// The weights, then the base: the shaders' `unpack` uniform.
@(require_results)
dem_unpack_weights_and_base :: proc(self: ^Dem_Unpack) -> [4]f32 {
	return {self.weights[0], self.weights[1], self.weights[2], self.base}
}

// Where a terrain tile reads a DEM: DEM uv = tile uv · `scale` + `offset`,
// the sub-rect that the tile covers of its own DEM or an ancestor's.
Dem_Coords :: struct {
	scale:  f32,
	offset: [2]f32,
}

// The whole DEM tile.
DEM_COORDS_OWN :: Dem_Coords {
	scale  = 1.0,
	offset = {0.0, 0.0},
}

// The unexaggerated height at `uv` (0 to 1 across the tile, y down) of a
// DEM with `dim` pixels a side, read through `coords`; 0 where `dim` is 0.
// `texel` decodes the bordered texel at `x`, `y`, each in `0..=dim + 3`; the
// second form gives it `data`.
//
// Interpolates bilinearly, in `f32`, around the texel coordinate
// `(uv · scale + offset) · dim + 1.5`, clamped to the bordered texels.
sample :: proc {
	sample_plain,
	sample_data,
}

@(private = "file")
sample_plain :: proc(dim: u32, coords: Dem_Coords, uv: [2]f32, $texel: proc(x, y: u32) -> f32) -> f32 {
	return sample_data(dim, coords, uv, proc(x, y: u32, _: int) -> f32 {return texel(x, y)}, 0)
}

@(private = "file")
sample_data :: proc(
	dim: u32,
	coords: Dem_Coords,
	uv: [2]f32,
	$texel: proc(x, y: u32, data: $D) -> f32,
	data: D,
) -> f32 {
	if dim == 0 {
		return 0.0
	}
	tap :: proc(at: f32, last: i64) -> (first, second: u32, t: f32) {
		floor := math.floor(at)
		column := support.saturating_cast(i64, floor)
		first = u32(clamp(column, 0, last))
		second = u32(clamp(column + 1, 0, last))
		return first, second, at - floor
	}
	last := i64(dim) + 3
	size := f32(dim)
	x0, x1, fx := tap((uv[0] * coords.scale + coords.offset[0]) * size + 1.5, last)
	y0, y1, fy := tap((uv[1] * coords.scale + coords.offset[1]) * size + 1.5, last)
	mix :: proc(a, b, t: f32) -> f32 {
		return a * (1.0 - t) + b * t
	}
	top := mix(texel(x0, y0, data), texel(x1, y0, data), fx)
	bottom := mix(texel(x0, y1, data), texel(x1, y1, data), fx)
	return mix(top, bottom, fy)
}
