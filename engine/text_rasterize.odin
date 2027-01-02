package mln_engine

@(require) import "base:runtime" // feature: font-face-shaper
@(require) import "core:math" // feature: font-face-shaper
@(require) import "core:simd" // feature: font-face-shaper
@(require) import "core:slice" // feature: font-face-shaper

@(require) import mln_style "mln:style" // feature: font-face-shaper
@(require) import "mln:support" // feature: font-face-shaper
@(require) import ab_glyph_rasterizer "mln:third_party/ab_glyph_rasterizer" // feature: font-face-shaper
@(require) import font_types "mln:third_party/font_types" // feature: font-face-shaper
@(require) import read_fonts "mln:third_party/read_fonts" // feature: font-face-shaper
@(require) import skrifa "mln:third_party/skrifa" // feature: font-face-shaper

// A font face's glyph bitmaps. A face gives an outline in the 24 px/em units of
// layouts, from skrifa, or from CoreText for a system font whose outlines skrifa
// doesn't read; the atlas takes a signed distance field of 32 px/em, measured from
// that outline.
//
// A glyph with colors draws from the font's color tables instead
// (text_colr.odin). One without colors or an outline gives an empty glyph.

when FEATURE_FONT_FACE_SHAPER {
	// One piece of an outline, in pixels with y up.
	@(private)
	Segment :: union #no_nil {
		Segment_Line,
		Segment_Quad,
		Segment_Cubic,
	}

	@(private)
	Segment_Line :: struct {
		from: ab_glyph_rasterizer.Point,
		to:   ab_glyph_rasterizer.Point,
	}

	@(private)
	Segment_Quad :: struct {
		from:    ab_glyph_rasterizer.Point,
		control: ab_glyph_rasterizer.Point,
		to:      ab_glyph_rasterizer.Point,
	}

	@(private)
	Segment_Cubic :: struct {
		from:      ab_glyph_rasterizer.Point,
		control_a: ab_glyph_rasterizer.Point,
		control_b: ab_glyph_rasterizer.Point,
		to:        ab_glyph_rasterizer.Point,
	}

	// The closed contours of a drawn outline and their control box.
	//
	// Make one with `outline_default`; free it with `outline_destroy`. An
	// outline is drawn into `&outline.path_sink`.
	@(private)
	Outline :: struct {
		path_sink: read_fonts.Path_Sink,
		segments:  [dynamic]Segment, // Owned.
		start:     Maybe(ab_glyph_rasterizer.Point),
		current:   ab_glyph_rasterizer.Point,
		// The control box: `[x_min, y_min, x_max, y_max]`.
		bounds:    Maybe([4]f32),
	}

	// No contours, in a list that grows in `allocator`. Free it with
	// `outline_destroy`.
	@(private, require_results)
	outline_default :: proc(allocator := context.allocator) -> Outline {
		return {path_sink = {vtable = &outline_path_sink_vtable}, segments = make([dynamic]Segment, allocator)}
	}

	// Frees the segments.
	@(private)
	outline_destroy :: proc(self: ^Outline) {
		delete(self.segments)
		self^ = {}
	}

	@(private = "file")
	outline_clear :: proc(self: ^Outline) {
		clear(&self.segments)
		self.start = nil
		self.current = {}
		self.bounds = nil
	}

	@(private = "file")
	outline_add_point :: proc(self: ^Outline, x, y: f32) -> ab_glyph_rasterizer.Point {
		if bounds, ok := self.bounds.?; ok {
			x_min, y_min, x_max, y_max := bounds[0], bounds[1], bounds[2], bounds[3]
			self.bounds = [4]f32 {
				support.min_num(x_min, x),
				support.min_num(y_min, y),
				support.max_num(x_max, x),
				support.max_num(y_max, y),
			}
		} else {
			self.bounds = [4]f32{x, y, x, y}
		}
		return {x, y}
	}

	// Left, top, width and height rounded out to whole pixels. An
	// oversized glyph keeps its advance but has an empty bitmap.
	@(private, require_results)
	outline_bitmap_box :: proc(self: ^Outline) -> (left: i32, top: i32, width: u32, height: u32) {
		bounds := self.bounds.? or_else {}
		x_min, y_min, x_max, y_max := f64(bounds[0]), f64(bounds[1]), f64(bounds[2]), f64(bounds[3])
		left_, bottom_ := support.floor(x_min), support.floor(y_min)
		right_, top_ := support.ceil(x_max), support.ceil(y_max)
		width_, height_ := right_ - left_, top_ - bottom_
		if width_ > f64(GLYPH_MAX_DIMENSION) || height_ > f64(GLYPH_MAX_DIMENSION) {
			return 0, 0, 0, 0
		}
		for v in ([4]f64{left_, bottom_, right_, top_}) {
			if !(-32768.0 <= v && v <= 32767.0) {
				return 0, 0, 0, 0
			}
		}
		left, top = support.saturating_cast(i32, left_), support.saturating_cast(i32, top_)
		width, height = support.saturating_cast(u32, width_), support.saturating_cast(u32, height_)
		return left, top, width, height
	}

	@(private = "file")
	outline_close_contour :: proc(self: ^Outline) {
		start, ok := self.start.?
		self.start = nil
		if ok && start != self.current {
			append(&self.segments, Segment_Line{self.current, start})
		}
	}

	@(private = "file", rodata)
	outline_path_sink_vtable := read_fonts.Path_Sink_VTable {
		move_to  = outline_move_to,
		line_to  = outline_line_to,
		quad_to  = outline_quad_to,
		curve_to = outline_curve_to,
		close    = outline_close,
	}

	@(private = "file")
	outline_move_to :: proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		self := container_of(sink, Outline, "path_sink")
		outline_close_contour(self)
		self.current = outline_add_point(self, x, y)
		self.start = self.current
	}

	@(private = "file")
	outline_line_to :: proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		self := container_of(sink, Outline, "path_sink")
		to := outline_add_point(self, x, y)
		append(&self.segments, Segment_Line{self.current, to})
		self.current = to
	}

	@(private = "file")
	outline_quad_to :: proc(sink: ^read_fonts.Path_Sink, cx0, cy0, x, y: f32) {
		self := container_of(sink, Outline, "path_sink")
		c := outline_add_point(self, cx0, cy0)
		to := outline_add_point(self, x, y)
		append(&self.segments, Segment_Quad{self.current, c, to})
		self.current = to
	}

	@(private = "file")
	outline_curve_to :: proc(sink: ^read_fonts.Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		self := container_of(sink, Outline, "path_sink")
		c0 := outline_add_point(self, cx0, cy0)
		c1 := outline_add_point(self, cx1, cy1)
		to := outline_add_point(self, x, y)
		append(&self.segments, Segment_Cubic{self.current, c0, c1, to})
		self.current = to
	}

	@(private = "file")
	outline_close :: proc(sink: ^read_fonts.Path_Sink) {
		outline_close_contour(container_of(sink, Outline, "path_sink"))
	}

	// The texels of a field per pixel of an outline.
	@(private)
	FIELD_DENSITY :: f32(32.0) / f32(SDF_FONT_SIZE)

	// The margin of six units for halos is eight texels, and the atlas adds the last.
	@(private = "file")
	FIELD_PAD :: u32(7)

	// How many texels from an outline a field's values reach.
	@(private = "file")
	FIELD_RADIUS :: 8.0 * FIELD_DENSITY

	// The signed distances from texel centers to an outline of lines. Only lines
	// within six units of an outline's can affect what a field holds.
	//
	// Make one with `distance_field_default`, and free it with
	// `distance_field_destroy`. Use it again after `distance_field_reset`.
	@(private)
	Distance_Field :: struct {
		// How much of each texel is within the outline.
		coverage: ab_glyph_rasterizer.Rasterizer, // Owned.
		// The squared distance of each texel, four at a time.
		squared:  [dynamic]#simd[4]f32, // Owned.
		// How many `squared` a row has.
		stride:   int,
		// How many more distances to compute. Past them the coverage gives a field
		// at a bounded cost, which caps the work on pathological outlines.
		budget:   int,
	}

	// Empty buffers, which grow in `allocator`. Free them with
	// `distance_field_destroy`.
	@(private, require_results)
	distance_field_default :: proc(allocator := context.allocator) -> Distance_Field {
		return {
			coverage = ab_glyph_rasterizer.rasterizer_make(0, 0, allocator),
			squared = make([dynamic]#simd[4]f32, allocator),
		}
	}

	@(private)
	distance_field_destroy :: proc(self: ^Distance_Field) {
		ab_glyph_rasterizer.rasterizer_destroy(&self.coverage)
		delete(self.squared)
		self^ = {}
	}

	// How far from a line a texel's distance can be lower than its stored one.
	@(private = "file")
	FIELD_REACH :: f32(FIELD_PAD + 1)

	// Clears the field for an outline in `size` texels.
	@(private)
	distance_field_reset :: proc(self: ^Distance_Field, size: mln_style.Size) {
		ab_glyph_rasterizer.rasterizer_reset(&self.coverage, int(size.width), int(size.height))
		self.stride = support.div_ceil(int(size.width), 4)
		clear(&self.squared)
		resize(&self.squared, self.stride * int(size.height))
		slice.fill(self.squared[:], (#simd[4]f32)(FIELD_REACH * FIELD_REACH))
		self.budget = 2_000_000
	}

	// Adds the line from `a` to `b`, in texels with y down, of a closed contour.
	@(private = "file")
	distance_field_add_line :: proc(self: ^Distance_Field, a, b: ab_glyph_rasterizer.Point) {
		ab_glyph_rasterizer.rasterizer_draw_line(&self.coverage, a, b)
		delta := b - a
		length_squared := delta.x * delta.x + delta.y * delta.y
		if length_squared == 0.0 || self.budget == 0 {
			return
		}
		inverse := 1.0 / length_squared
		span :: proc(a, b: f32, limit: int) -> support.Range(int) {
			low := support.saturating_cast(int, support.ceil(support.min_num(a, b) - FIELD_REACH - 0.5))
			high := support.saturating_cast(int, support.floor(support.max_num(a, b) + FIELD_REACH + 0.5))
			return {clamp(low, 0, limit), clamp(high, 0, limit)}
		}
		// Rounded out to four texels at a time: past the reach a line can't lower
		// a stored distance.
		xs := span(a.x, b.x, self.stride * 4)
		xs = {xs.start / 4, support.div_ceil(xs.end, 4)}
		ys := span(a.y, b.y, len(self.squared) / self.stride)
		self.budget = max(self.budget - 4 * max(xs.end - xs.start, 0) * max(ys.end - ys.start, 0), 0)
		if self.budget == 0 {
			return
		}
		first := #simd[4]f32{0.5, 1.5, 2.5, 3.5} + (#simd[4]f32)(f32(xs.start * 4) - a.x)
		for y in ys.start ..< ys.end {
			dy := (#simd[4]f32)(f32(y) + 0.5 - a.y)
			dx := first
			for &squared in self.squared[y * self.stride:][xs.start:max(xs.start, xs.end)] {
				t := (dx * delta.x + dy * delta.y) * inverse
				t = simd.min(simd.max(t, 0.0), 1.0)
				to_x := dx - t * delta.x
				to_y := dy - t * delta.y
				squared = simd.min(squared, to_x * to_x + to_y * to_y)
				dx += 4.0
			}
		}
	}

	// The field of the lines added, `size` texels large as `distance_field_reset` was
	// told. Returns memory from `allocator`; free it with
	// `mln_style.bitmap_image_destroy`.
	@(private, require_results)
	distance_field_finish :: proc(
		self: ^Distance_Field,
		size: mln_style.Size,
		allocator := context.allocator,
	) -> mln_style.Alpha_Image {
		Env :: struct {
			field:   ^Distance_Field,
			data:    []u8,
			width:   int,
			// A contour inside another filled contour isn't an edge of the
			// silhouette: then the field is of the union, including for fonts
			// that omit the overlap flag.
			overlap: bool,
		}
		bitmap := mln_style.bitmap_image_make(mln_style.Exclusive, size, allocator)
		env := Env{self, bitmap.data[:], int(size.width), self.budget == 0}
		ab_glyph_rasterizer.rasterizer_for_each_pixel_2d(&self.coverage, proc(x, y: u32, alpha: f32, env: ^Env) {
				x, y := int(x), int(y)
				env.overlap ||= alpha > 1.001
				squares := transmute([4]f32)env.field.squared[y * env.field.stride + x / 4]
				distance := math.copy_sign(math.sqrt(squares[x % 4]), alpha - 0.5)
				value := support.round(255.0 * (0.75 + distance / FIELD_RADIUS))
				env.data[y * env.width + x] = support.saturating_cast(u8, value)
			}, &env)
		if !env.overlap {
			return bitmap
		}
		defer mln_style.bitmap_image_destroy(&bitmap)
		ab_glyph_rasterizer.rasterizer_for_each_pixel(&self.coverage, proc(i: int, alpha: f32, data: []u8) {
				data[i] = support.saturating_cast(u8, support.round(alpha * 255.0))
			}, bitmap.data[:])
		return transform_raster_to_sdf(&bitmap, f64(FIELD_RADIUS), 0.25, allocator)
	}

	// Adds a quadratic Bézier curve as 2^k lines of
	// equal parameter steps, the fewest that keep the curve's second difference
	// within a quarter pixel on each axis (a sixteenth of a pixel off the
	// curve at most).
	@(private = "file")
	draw_quad :: proc(field: ^Distance_Field, p0, p1, p2: ab_glyph_rasterizer.Point) {
		a := p0 - p1 * 2.0 + p2
		deviation := support.max_num(abs(a.x), abs(a.y))
		pieces := u32(1)
		for deviation > 0.25 && pieces < 1 << 16 {
			deviation /= 4.0
			pieces *= 2
		}
		from := p0
		for i in 1 ..= pieces {
			t := f32(i) / f32(pieces)
			u := 1.0 - t
			to := p2 if i == pieces else p0 * (u * u) + p1 * (2.0 * u * t) + p2 * (t * t)
			distance_field_add_line(field, from, to)
			from = to
		}
	}

	// Adds a cubic Bézier curve as lines, halving it until
	// both control points lie within half a pixel, on each axis, of where a
	// straight line would put them.
	@(private = "file")
	draw_cubic :: proc(field: ^Distance_Field, p0, p1, p2, p3: ab_glyph_rasterizer.Point, depth: u32) {
		off :: proc(v: ab_glyph_rasterizer.Point) -> bool {
			return abs(v.x) > 0.5 || abs(v.y) > 0.5
		}
		if depth < 16 && (off(p3 * 2.0 - p2 * 3.0 + p0) || off(p3 - p1 * 3.0 + p0 * 2.0)) {
			half :: proc(a, b: ab_glyph_rasterizer.Point) -> ab_glyph_rasterizer.Point {
				return (a + b) * 0.5
			}
			p01, p12, p23 := half(p0, p1), half(p1, p2), half(p2, p3)
			p012, p123 := half(p01, p12), half(p12, p23)
			mid := half(p012, p123)
			draw_cubic(field, p0, p01, p012, mid, depth + 1)
			draw_cubic(field, mid, p123, p23, p3, depth + 1)
		} else {
			distance_field_add_line(field, p0, p3)
		}
	}

	// Where an outline goes in a field: its point (`left`, `top`), with y up, at
	// (`pad`, `pad`), `density` texels to a pixel.
	@(private)
	Outline_Placement :: struct {
		left:    f32,
		top:     f32,
		density: f32,
		pad:     f32,
	}

	// Adds `segments`, closed contours, to `field`.
	@(private)
	distance_field_add :: proc(field: ^Distance_Field, segments: []Segment, placement: Outline_Placement) {
		place :: #force_inline proc(at: Outline_Placement, p: ab_glyph_rasterizer.Point) -> ab_glyph_rasterizer.Point {
			return {(p.x - at.left) * at.density + at.pad, (at.top - p.y) * at.density + at.pad}
		}
		for segment in segments {
			switch s in segment {
			case Segment_Line:
				distance_field_add_line(field, place(placement, s.from), place(placement, s.to))
			case Segment_Quad:
				draw_quad(field, place(placement, s.from), place(placement, s.control), place(placement, s.to))
			case Segment_Cubic:
				draw_cubic(
					field,
					place(placement, s.from),
					place(placement, s.control_a),
					place(placement, s.control_b),
					place(placement, s.to),
					0,
				)
			}
		}
	}

	// The buffers that drawing a glyph reuses. Free them with
	// `raster_scratch_destroy`.
	@(private = "file")
	Raster_Scratch :: struct {
		outline: Outline, // Owned.
		field:   Distance_Field, // Owned.
	}

	@(private = "file")
	raster_scratch_destroy :: proc(self: ^Raster_Scratch) {
		outline_destroy(&self.outline)
		distance_field_destroy(&self.field)
		self^ = {}
	}

	@(private = "file", thread_local)
	thread_scratch: Raster_Scratch

	// The calling thread's scratch buffers. They live on
	// `support.process_allocator()`; the first use on a thread makes them and
	// registers their destructor (`support.thread_destructor_register`).
	@(private = "file")
	raster_scratch :: proc() -> ^Raster_Scratch {
		if thread_scratch.field.coverage.allocator.procedure == nil {
			allocator := support.process_allocator()
			thread_scratch = {
				outline = outline_default(allocator),
				field   = distance_field_default(allocator),
			}
			support.thread_destructor_register({
				run = proc(data: rawptr) {
					raster_scratch_destroy(&thread_scratch)
				},
			})
		}
		return &thread_scratch
	}

	// Draws `glyph`'s outline into `outline`, and returns its advance; `ok` is false
	// when the face can't draw it.
	@(private = "file", require_results)
	draw :: proc(face: ^Face, glyph: u16, outline: ^Outline) -> (advance: f32, ok: bool) {
		id := font_types.Glyph_Id(u32(glyph))
		when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
			if outlines := face_core_text_outlines(face); outlines != nil {
				outlines_draw(outlines, glyph, &outline.path_sink) or_return
				// The font's own advance, which shaping uses too, rather than
				// CoreText's, which can differ. An `hvgl` glyph is built of parts,
				// whose contours can overlap.
				scaler := face_scaler(face)
				if scaler == nil {
					return 0.0, false
				}
				linear := skrifa.scaler_font_linear_glyph_metrics(scaler)
				return read_fonts.scaled_glyph_metrics_h_advance(&linear, id), true
			}
		}
		scaler := face_scaler(face)
		if scaler == nil {
			return 0.0, false
		}
		scaled := skrifa.scaler_font_outline(scaler, id) or_return
		metrics, err := skrifa.scaler_outline_draw(&scaled, read_fonts.Draw_Memory_Scratch{}, &outline.path_sink)
		if err != nil {
			return 0.0, false
		}
		return metrics.h_advance.? or_else 0.0, true
	}

	// Draws `glyph`, ready for the atlas: in color from the font's `COLR` table or
	// its embedded bitmaps, at `scale` of `COLOR_SCALE_BUCKETS`, or else its outline
	// as a distance field of `FIELD_DENSITY`, whatever the scale. Returns memory from
	// `allocator`; free it with `glyph_destroy`.
	@(private, require_results)
	rasterize_atlas_glyph :: proc(
		face: ^Face,
		glyph: Glyph_ID,
		scale: u8,
		palette: Palette_Indices,
		allocator := context.allocator,
	) -> Glyph {
		if color, ok := rasterize_color_glyph(face, glyph, scale, palette, allocator); ok {
			return color
		}
		if color, ok := rasterize_bitmap_glyph(face, glyph, scale, allocator); ok {
			return color
		}
		return rasterize_outline(face, glyph, allocator)
	}

	// The distance field of `glyph`'s outline. Returns memory from
	// `allocator`; free it with `glyph_destroy`.
	@(private = "file", require_results)
	rasterize_outline :: proc(face: ^Face, glyph: Glyph_ID, allocator: runtime.Allocator) -> Glyph {
		scratch := raster_scratch()
		border := u32(GLYPH_BORDER_SIZE)

		outline_clear(&scratch.outline)
		advance, drawn := draw(face, glyph.code, &scratch.outline)
		if drawn {
			outline_close_contour(&scratch.outline)
			advance = support.round(advance)
		} else {
			outline_clear(&scratch.outline)
			advance = 0.0
		}

		left, top, width, rows := outline_bitmap_box(&scratch.outline)
		result := Glyph {
			id = glyph,
			metrics = {
				width = width + border * 2,
				height = rows + border * 2,
				left = f32(left),
				top = f32(top - SDF_FONT_SIZE - i32(border)),
				advance = support.saturating_cast(u32, advance),
			},
		}
		if width == 0 || rows == 0 || len(scratch.outline.segments) == 0 {
			return result
		}
		texels :: proc(length: u32) -> u32 {
			return support.saturating_cast(u32, support.ceil(f32(length) * FIELD_DENSITY)) + 2 * FIELD_PAD
		}
		size := mln_style.Size{texels(width), texels(rows)}
		distance_field_reset(&scratch.field, size)
		placement := Outline_Placement{f32(left), f32(top), FIELD_DENSITY, f32(FIELD_PAD)}
		distance_field_add(&scratch.field, scratch.outline.segments[:], placement)
		result.metrics.texture_scale = FIELD_DENSITY
		result.metrics.paint = GLYPH_PAINT_OUTLINE
		result.bitmap = distance_field_finish(&scratch.field, size, allocator)
		return result
	}
}
