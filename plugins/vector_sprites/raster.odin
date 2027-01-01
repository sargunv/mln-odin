package mln_plugins_vector_sprites

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "mln:support"
import kurbo "mln:third_party/kurbo"
import vello_common "mln:third_party/vello_common"

// The coverage of paths, and the pixels that paints blend by it.

@(private)
Fill_Rule :: vello_common.Fill

// Premultiplied colors, from the top left. Free it with `canvas_destroy`.
@(private)
Canvas :: struct {
	width, height: int,
	pixels:        [][4]f32, // Owned.
	allocator:     runtime.Allocator,
}

// A transparent canvas. Returns memory from `allocator`.
@(private, require_results)
canvas_make :: proc(width, height: int, allocator: runtime.Allocator) -> Canvas {
	return {width, height, make([][4]f32, width * height, allocator), allocator}
}

@(private)
canvas_destroy :: proc(self: ^Canvas) {
	delete(self.pixels, self.allocator)
	self^ = {}
}

@(private)
Gradient_Stop :: struct {
	offset: f64,
	color:  Svg_Color,
}

@(private)
Gradient_Spread :: enum {
	Pad,
	Reflect,
	Repeat,
}

@(private)
Gradient :: struct {
	// At least two, by their offsets.
	stops:     []Gradient_Stop,
	spread:    Gradient_Spread,
	// From pixels to the units of what follows.
	inverse:   kurbo.Affine,
	is_radial: bool,
	// The ends of a linear gradient's line, or the focal point and the center of a
	// radial one.
	start:     [2]f64,
	end:       [2]f64,
	radius:    f64,
}

@(private)
Brush :: union #no_nil {
	Svg_Color,
	Gradient,
}

// The color of the gradient at `p`, in pixels.
@(private = "file", require_results)
gradient_at :: proc(self: ^Gradient, p: [2]f64) -> Svg_Color {
	q := kurbo.affine_apply(self.inverse, p)
	t: f64
	if self.is_radial {
		// Where the ray from the focal point through `q` meets the circle. A focal point
		// outside it is moved inside.
		focus := self.start - self.end
		if distance := linalg.length(focus); distance > self.radius * 0.999 {
			focus *= self.radius * 0.999 / distance
		}
		d := q - self.end - focus
		a := linalg.dot(d, d)
		if a > 0 {
			b := linalg.dot(focus, d)
			c_ := linalg.dot(focus, focus) - self.radius * self.radius
			t = a / (-b + math.sqrt(max(b * b - a * c_, 0)))
		}
	} else {
		line := self.end - self.start
		t = linalg.dot(q - self.start, line) / linalg.dot(line, line)
	}
	switch self.spread {
	case .Pad:
		t = clamp(t, 0, 1)
	case .Repeat:
		t -= support.floor(t)
	case .Reflect:
		t = abs(t - 2 * support.floor(t / 2 + 0.5))
	}
	if !(t > self.stops[0].offset) {
		return self.stops[0].color
	}
	for stop, i in self.stops[1:] {
		if t < stop.offset {
			before := self.stops[i]
			part := (t - before.offset) / (stop.offset - before.offset)
			return before.color + (stop.color - before.color) * Svg_Color(part)
		}
	}
	return self.stops[len(self.stops) - 1].color
}

// What turns paths into coverage. Free it with `raster_destroy`.
@(private)
Raster :: struct {
	width, height: int,
	generator:     vello_common.Strip_Generator, // Owned.
	storage:       vello_common.Strip_Storage, // Owned.
	// The pixel at the top left of what the last path covers, and its size.
	x, y:          int,
	columns, rows: int,
	// The coverage of a run.
	row:           []f32, // Owned.
	allocator:     runtime.Allocator,
}

@(private, require_results)
raster_make :: proc(width, height: int, allocator: runtime.Allocator) -> Raster {
	level := vello_common.level_detect()
	return {
		width = width,
		height = height,
		generator = vello_common.strip_generator_make(0, 0, level, allocator),
		storage = vello_common.strip_storage_make(allocator),
		row = make([]f32, width, allocator),
		allocator = allocator,
	}
}

@(private)
raster_destroy :: proc(self: ^Raster) {
	vello_common.strip_generator_destroy(&self.generator)
	vello_common.strip_storage_destroy(&self.storage)
	delete(self.row, self.allocator)
	self^ = {}
}

// The samples of a pixel: it is a tile of the rasterizer.
@(private = "file")
SAMPLES :: vello_common.TILE_WIDTH * vello_common.TILE_HEIGHT

// Takes the coverage of `path`, whose units `transform` maps to pixels, in place of the
// last one.
@(private)
raster_path :: proc(self: ^Raster, path: ^kurbo.Bez_Path, transform: kurbo.Affine, rule: Fill_Rule) {
	self.columns, self.rows = 0, 0
	if len(path.elements) == 0 {
		return
	}
	lower := [2]f64{math.INF_F64, math.INF_F64}
	upper := -lower
	for element in path.elements {
		el := kurbo.affine_apply_el(transform, element)
		if !kurbo.path_el_is_finite(el) {
			return
		}
		points: [3][2]f64
		count := 0
		switch e in el {
		case kurbo.Move_To:
			points[0], count = e.p, 1
		case kurbo.Line_To:
			points[0], count = e.p, 1
		case kurbo.Quad_To:
			points[0], points[1], count = e.p1, e.p2, 2
		case kurbo.Curve_To:
			points, count = {e.p1, e.p2, e.p3}, 3
		case kurbo.Close_Path:
		}
		for p in points[:count] {
			lower = {min(lower.x, p.x), min(lower.y, p.y)}
			upper = {max(upper.x, p.x), max(upper.y, p.y)}
		}
	}
	x0 := clamp(support.saturating_cast(int, support.floor(lower.x)), 0, self.width)
	y0 := clamp(support.saturating_cast(int, support.floor(lower.y)), 0, self.height)
	x1 := clamp(support.saturating_cast(int, support.ceil(upper.x)), 0, self.width)
	y1 := clamp(support.saturating_cast(int, support.ceil(upper.y)), 0, self.height)
	if x0 >= x1 || y0 >= y1 {
		return
	}
	self.x, self.y, self.columns, self.rows = x0, y0, x1 - x0, y1 - y0
	samples := kurbo.affine_mul(
		kurbo.affine_scale_non_uniform(vello_common.TILE_WIDTH, vello_common.TILE_HEIGHT),
		kurbo.affine_translate({-f64(x0), -f64(y0)}),
	)
	vello_common.strip_generator_reset(
		&self.generator,
		u16(self.columns * vello_common.TILE_WIDTH),
		u16(self.rows * vello_common.TILE_HEIGHT),
	)
	vello_common.strip_storage_clear(&self.storage)
	vello_common.strip_generator_generate_filled_path(
		&self.generator,
		path.elements[:],
		rule,
		kurbo.affine_mul(samples, transform),
		&self.storage,
	)
}

// The coverage of the pixels from `x` on in the row `y`.
@(private)
Raster_Run :: struct {
	x, y:     int,
	coverage: []f32, // Borrowed: valid until the next run.
}

@(private)
Raster_Runs :: struct {
	raster:   ^Raster, // Borrowed: valid until the next path.
	segments: vello_common.Strip_Fill_Segments,
}

// The pixels that the last path covers. Loop with `for run in raster_runs_next(&it)`.
@(private)
raster_runs :: proc(self: ^Raster) -> Raster_Runs {
	return {
		raster = self,
		segments = vello_common.strip_fill_segments(
			self.storage.strips[:] if self.columns > 0 else nil,
			{0, 0, u16(self.columns), u16(self.rows)},
		),
	}
}

@(private)
raster_runs_next :: proc(it: ^Raster_Runs) -> (run: Raster_Run, ok: bool) {
	self := it.raster
	segment := vello_common.strip_fill_segments_next(&it.segments) or_return
	x0, x1 := int(segment.tile_x0), int(segment.tile_x1)
	run = {self.x + x0, self.y + int(segment.tile_y), self.row[:x1 - x0]}
	alphas, partial := segment.alpha_idx.?
	for &coverage, i in run.coverage {
		coverage = 1
		if partial {
			sum := u32(0)
			for value in self.storage.alphas[int(alphas) + i * SAMPLES:][:SAMPLES] {
				sum += u32(value)
			}
			coverage = f32(sum) / (255 * SAMPLES)
		}
	}
	return run, true
}

// Blends `brush` over the pixels that the raster's path covers.
@(private)
canvas_draw :: proc(self: ^Canvas, raster: ^Raster, brush: Brush, opacity: f64) {
	premultiplied :: proc(color: Svg_Color, opacity: f64) -> [4]f32 {
		a := f32(color.a * opacity)
		return {f32(color.r) * a, f32(color.g) * a, f32(color.b) * a, a}
	}
	brush := brush
	solid, is_solid := brush.(Svg_Color)
	color := premultiplied(solid, opacity)
	runs := raster_runs(raster)
	for run in raster_runs_next(&runs) {
		pixels := self.pixels[run.y * self.width + run.x:][:len(run.coverage)]
		for &pixel, i in pixels {
			if !is_solid {
				if gradient, ok := &brush.(Gradient); ok {
					p := [2]f64{f64(run.x + i) + 0.5, f64(run.y) + 0.5}
					color = premultiplied(gradient_at(gradient, p), opacity)
				}
			}
			source := color * run.coverage[i]
			pixel = source + pixel * (1 - source.a)
		}
	}
}

// Blends `layer`, whose pixels count by `coverage`, over the canvas of its size.
@(private)
canvas_draw_layer :: proc(self: ^Canvas, layer: ^Canvas, coverage: []f32) {
	for &pixel, i in self.pixels {
		source := layer.pixels[i] * coverage[i]
		pixel = source + pixel * (1 - source.a)
	}
}
