package mln_third_party_ab_glyph_rasterizer

// Forked/repurposed from `font-rs` code: https://github.com/raphlinus/font-rs
// Copyright 2015 Google Inc. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// Modifications copyright (C) 2020 Alex Butler
//
// Cubic bezier drawing adapted from stb_truetype: https://github.com/nothings/stb

import "base:runtime"
import "core:math"

import "mln:support"

// The coverage that the lines drawn so far give the pixels of a grid.
Rasterizer :: struct {
	width:     int,
	height:    int,
	a:         [dynamic]f32, // Owned.
	allocator: runtime.Allocator,
}

// Allocates a new rasterizer that can draw onto a `width` x `height` alpha grid.
//
//     rasterizer := rasterizer_make(14, 38)
//     defer rasterizer_destroy(&rasterizer)
//
// Returns memory from `allocator`; free with `rasterizer_destroy`.
rasterizer_make :: proc(width, height: int, allocator := context.allocator) -> Rasterizer {
	return {
		width = width,
		height = height,
		a = make([dynamic]f32, width * height + 4, allocator),
		allocator = allocator,
	}
}

// Frees the alpha grid.
rasterizer_destroy :: proc(r: ^Rasterizer) {
	delete(r.a)
	r^ = {}
}

// Resets the rasterizer to an empty `width` x `height` alpha grid. This method behaves as if
// the Rasterizer were re-created, with the advantage of not allocating if the total number of
// pixels of the grid does not increase.
//
//     rasterizer_reset(&rasterizer, 12, 24)
rasterizer_reset :: proc(r: ^Rasterizer, width, height: int) {
	r.width = width
	r.height = height
	clear(&r.a)
	resize(&r.a, width * height + 4)
}

// Adds a straight line from `p0` to `p1` to the outline.
//
//     rasterizer_draw_line(&rasterizer, {0.0, 0.48}, {1.22, 0.48})
rasterizer_draw_line :: proc(r: ^Rasterizer, p0, p1: Point) {
	// Where the grid has no cell for `a_get`, the rest of the row is skipped,
	// the step of `x` to the next one included.

	if abs(p0.y - p1.y) <= math.F32_EPSILON {
		return
	}
	dir: f32
	p0, p1 := p0, p1
	if p0.y < p1.y {
		dir = 1.0
	} else {
		dir, p0, p1 = -1.0, p1, p0
	}
	dxdy := (p1.x - p0.x) / (p1.y - p0.y)
	x := p0.x
	y0 := support.saturating_cast(uint, p0.y) // a negative one is row 0
	if p0.y < 0.0 {
		x -= p0.y * dxdy
	}
	for y in y0 ..< min(uint(r.height), support.saturating_cast(uint, support.ceil(p1.y))) {
		linestart := int(y) * r.width
		dy := support.min_num(f32(y + 1), p1.y) - support.max_num(f32(y), p0.y)
		xnext := x + dxdy * dy
		d := dy * dir
		x0, x1 := x, xnext
		if !(x < xnext) {
			x0, x1 = xnext, x
		}
		x0floor := support.floor(x0)
		x0i := support.saturating_cast(i32, x0floor)
		x1ceil := support.ceil(x1)
		x1i := support.saturating_cast(i32, x1ceil)
		linestart_x0i := linestart + int(x0i)
		if linestart_x0i < 0 {
			continue
		}
		// The i32 and index arithmetic wraps for coordinates far off the grid.
		if x1i <= x0i + 1 {
			xmf := 0.5 * (x + xnext) - x0floor
			v := a_get(r, linestart_x0i) or_continue
			v^ += d - d * xmf
			v = a_get(r, linestart_x0i + 1) or_continue
			v^ += d * xmf
		} else {
			s := 1 / (x1 - x0)
			x0f := x0 - x0floor
			a0 := 0.5 * s * (1.0 - x0f) * (1.0 - x0f)
			x1f := x1 - x1ceil + 1.0
			am := 0.5 * s * x1f * x1f
			v := a_get(r, linestart_x0i) or_continue
			v^ += d * a0
			if x1i == x0i + 2 {
				v = a_get(r, linestart_x0i + 1) or_continue
				v^ += d * (1.0 - a0 - am)
			} else {
				a1 := s * (1.5 - x0f)
				v = a_get(r, linestart_x0i + 1) or_continue
				v^ += d * (a1 - a0)
				for xi in x0i + 2 ..< x1i - 1 {
					// Skips this `xi`, not the row.
					w := a_get(r, linestart + int(xi)) or_continue
					w^ += d * s
				}
				a2 := a1 + f32(x1i - x0i - 3) * s
				v = a_get(r, linestart + int(x1i - 1)) or_continue
				v^ += d * (1.0 - a2 - am)
			}
			v = a_get(r, linestart + int(x1i)) or_continue
			v^ += d * am
		}
		x = xnext
	}
}

// Run a callback for each pixel `index` & `alpha`, with indices in `0..width * height`.
//
// An `alpha` coverage value of `0.0` means the pixel is not covered at all by the glyph,
// whereas a value of `1.0` (or greater) means the pixel is totally covered.
//
// `px_fn` gets `data` last.
//
//     pixels := make([]u8, width * height)
//     rasterizer_for_each_pixel(&rasterizer, proc(index: int, alpha: f32, pixels: []u8) {
//         pixels[index] = u8(alpha * 255.0)
//     }, pixels)
rasterizer_for_each_pixel :: proc(r: ^Rasterizer, px_fn: proc(index: int, alpha: f32, data: $D), data: D) {
	acc: f32 = 0.0
	for c, idx in r.a[:r.width * r.height] {
		acc += c
		px_fn(idx, abs(acc), data)
	}
}

// Run a callback for each pixel x position, y position & alpha.
//
// The pixels come row by row, as `rasterizer_for_each_pixel` gives them.
//
//     rasterizer_for_each_pixel_2d(&rasterizer, proc(x, y: u32, alpha: f32, image: ^Img) {
//         img_set_pixel(image, x, y, u8(alpha * 255.0))
//     }, &image)
rasterizer_for_each_pixel_2d :: proc(r: ^Rasterizer, px_fn: proc(x, y: u32, alpha: f32, data: $D), data: D) {
	acc: f32 = 0.0
	for y in 0 ..< r.height {
		for c, x in r.a[y * r.width:][:r.width] {
			acc += c
			px_fn(u32(x), u32(y), abs(acc), data)
		}
	}
}

// The cell at `i`, or false when `i` is out of the grid.
@(private = "file")
a_get :: #force_inline proc(r: ^Rasterizer, i: int) -> (^f32, bool) {
	if i < 0 || i >= len(r.a) {
		return nil, false
	}
	return &r.a[i], true
}
