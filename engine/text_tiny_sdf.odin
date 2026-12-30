package mln_engine

import "core:math"
import "core:slice"

import mln_style "mln:style"
import "mln:support"

// Based on https://github.com/mapbox/tiny-sdf, which is in turn based on
// the Felzenszwalb/Huttenlocher distance transform paper
// (https://cs.brown.edu/~pff/papers/dt-final.pdf).

// The distances are `f32`, which is faster than `f64` and rounds a rare
// pixel one level away from it.
@(private = "file")
INF :: f32(1e20)

// One parabola of the lower envelope: rooted at `root` with the height
// `value` (and precomputed `height = value + root * root`), and lowest from
// `start` until the next parabola's `start`.
@(private = "file")
Parabola :: struct {
	root:   f32,
	value:  f32,
	height: f32,
	start:  f32,
}

// 1D squared distance transform of `line`, in place. `envelope` is scratch.
@(private = "file")
edt1d :: proc(line: []f32, envelope: ^[dynamic]Parabola) {
	// A uniform line, such as a column of a glyph's padding, transforms to
	// itself.
	if len(line) <= 1 || slice.all_of(line[1:], line[0]) {
		return
	}

	// The lower envelope of the parabolas. A parabola at INF is never the
	// lowest while one isn't, so the envelope leaves them out; a line of
	// nothing but INF is uniform.
	clear(envelope)
	for value, i in line {
		if value >= INF {
			continue
		}
		q := f32(i)
		height := value + q * q
		start := -INF
		for len(envelope) > 0 {
			top := envelope[len(envelope) - 1]
			start = (height - top.height) / (2.0 * (q - top.root))
			if start > top.start {
				break
			}
			pop(envelope)
			start = -INF
		}
		append(envelope, Parabola{root = q, value = value, height = height, start = start})
	}

	if len(envelope) == 0 {
		return
	}
	current := envelope[0]
	next := 1
	for &out, i in line {
		q := f32(i)
		for next < len(envelope) && envelope[next].start < q {
			current = envelope[next]
			next += 1
		}
		distance := q - current.root
		out = distance * distance + current.value
	}
}

// 2D Euclidean distance transform of `data`, `width` pixels wide, in place:
// squared along the columns, then the rows' square roots.
@(private = "file")
edt :: proc(data: []f32, width: int, column: ^[dynamic]f32, envelope: ^[dynamic]Parabola) {
	for x in 0 ..< width {
		clear(column)
		for i := x; i < len(data); i += width {
			append(column, data[i])
		}
		edt1d(column[:], envelope)
		for value, y in column {
			data[x + y * width] = value
		}
	}
	for start := 0; start + width <= len(data); start += width {
		row := data[start:start + width]
		edt1d(row, envelope)
		for &pixel in row {
			pixel = math.sqrt(pixel)
		}
	}
}

// Reusable scratch buffers for `transform_raster_to_sdf_with`. Make one with
// `sdf_scratch_default` and free it with `sdf_scratch_destroy`.
Sdf_Scratch :: struct {
	grid_outer: [dynamic]f32, // Owned.
	grid_inner: [dynamic]f32, // Owned.
	column:     [dynamic]f32, // Owned.
	envelope:   [dynamic]Parabola, // Owned.
}

// Empty buffers, which grow in `allocator`. Free them with
// `sdf_scratch_destroy`.
@(require_results)
sdf_scratch_default :: proc(allocator := context.allocator) -> Sdf_Scratch {
	return {
		grid_outer = make([dynamic]f32, allocator),
		grid_inner = make([dynamic]f32, allocator),
		column = make([dynamic]f32, allocator),
		envelope = make([dynamic]Parabola, allocator),
	}
}

// Frees the buffers.
sdf_scratch_destroy :: proc(self: ^Sdf_Scratch) {
	delete(self.grid_outer)
	delete(self.grid_inner)
	delete(self.column)
	delete(self.envelope)
	self^ = {}
}

@(private = "file", thread_local)
thread_scratch: Sdf_Scratch

// The calling thread's scratch buffers. They live on
// `support.process_allocator()`; the first use on a thread makes them and
// registers their destructor (`support.thread_destructor_register`).
@(private = "file")
sdf_scratch :: proc() -> ^Sdf_Scratch {
	// Zero until the thread's first use, and again once its destructor ran.
	if thread_scratch.grid_outer.allocator.procedure == nil {
		thread_scratch = sdf_scratch_default(support.process_allocator())
		support.thread_destructor_register({
			run = proc(data: rawptr) {
				sdf_scratch_destroy(&thread_scratch)
			},
		})
	}
	return &thread_scratch
}

// The glyph with its coverage turned into a signed distance field, reusing
// `scratch`; a color glyph as it is. Takes ownership of `glyph`. The new bitmap
// comes from `allocator`; free the glyph with `glyph_destroy`.
@(require_results)
to_sdf_with :: proc(glyph: Glyph, scratch: ^Sdf_Scratch, allocator := context.allocator) -> Glyph {
	glyph := glyph
	if coverage, is_alpha := &glyph.bitmap.(mln_style.Alpha_Image); is_alpha {
		radius := 8.0 * f64(glyph_metrics_texture_scale(&glyph.metrics).x)
		sdf := transform_raster_to_sdf_with(coverage, radius, 0.25, scratch, allocator)
		mln_style.bitmap_image_destroy(coverage)
		glyph.bitmap = sdf
	}
	return glyph
}

// `to_sdf_with` with the calling thread's scratch buffers.
@(private, require_results)
to_sdf :: proc(glyph: Glyph, allocator := context.allocator) -> Glyph {
	return to_sdf_with(glyph, sdf_scratch(), allocator)
}

// Turns an alpha raster into a signed distance field of the same size,
// reusing thread-local scratch buffers. Returns memory from `allocator`; free it
// with `mln_style.bitmap_image_destroy`.
@(require_results)
transform_raster_to_sdf :: proc(
	raster_input: ^mln_style.Alpha_Image,
	radius: f64,
	cutoff: f64,
	allocator := context.allocator,
) -> mln_style.Alpha_Image {
	// Nothing here runs a transform inside another, so the thread's buffers are
	// used in place.
	return transform_raster_to_sdf_with(raster_input, radius, cutoff, sdf_scratch(), allocator)
}

// Turns an alpha raster into a signed distance field of the same size using
// caller-provided `scratch` buffers. Returns memory from `allocator`; free it
// with `mln_style.bitmap_image_destroy`.
@(require_results)
transform_raster_to_sdf_with :: proc(
	raster_input: ^mln_style.Alpha_Image,
	radius: f64,
	cutoff: f64,
	scratch: ^Sdf_Scratch,
	allocator := context.allocator,
) -> mln_style.Alpha_Image {
	width := int(raster_input.size.width)
	size := width * int(raster_input.size.height)
	if size == 0 {
		return mln_style.bitmap_image_make(mln_style.Exclusive, raster_input.size, allocator)
	}

	// `grid_outer` measures the distance to the glyph, and `grid_inner` the
	// distance to its outside: each starts at 0 where a pixel is what it
	// measures the distance to, at INF where it isn't, and in between where
	// the pixel is partly covered.
	clear(&scratch.grid_outer)
	clear(&scratch.grid_inner)
	reserve(&scratch.grid_outer, size)
	reserve(&scratch.grid_inner, size)
	// The raster has as many pixels as its size says.
	for alpha in raster_input.data[:size] {
		outer, inner: f32
		switch alpha {
		case 255:
			outer, inner = 0.0, INF
		case 0:
			outer, inner = INF, 0.0
		case:
			a := f64(alpha) / 255.0
			outer = f32(support.powi(support.max_num(0.5 - a, 0.0), 2))
			inner = f32(support.powi(support.max_num(a - 0.5, 0.0), 2))
		}
		append(&scratch.grid_outer, outer)
		append(&scratch.grid_inner, inner)
	}

	max_dimension := max(width, int(raster_input.size.height))
	reserve(&scratch.column, max_dimension)
	reserve(&scratch.envelope, max_dimension)
	edt(scratch.grid_outer[:], width, &scratch.column, &scratch.envelope)
	edt(scratch.grid_inner[:], width, &scratch.column, &scratch.envelope)

	data := make([dynamic]u8, 0, size, allocator)
	for outer, i in scratch.grid_outer {
		distance := f64(outer - scratch.grid_inner[i])
		append(&data, round_to_alpha(255.0 - 255.0 * (distance / radius + cutoff)))
	}
	return mln_style.Bitmap_Image(mln_style.Exclusive){size = raster_input.size, data = data}
}

// Rounds to the nearest integer, halfway cases away from zero, clamped to
// 0-255.
@(private = "file", require_results)
round_to_alpha :: proc(x: f64) -> u8 {
	switch {
	case x != x || x <= 0.0:
		return 0
	case x >= 255.0:
		return 255
	}
	whole := support.saturating_cast(u8, x)
	// The subtraction is exact.
	return whole + 1 if x - f64(whole) >= 0.5 else whole
}
